import Foundation
import Observation

/// Single source of truth for the GUI. All scanning is delegated to the same
/// services the CLI uses, so `--dump-json` and the window always agree.
@MainActor
@Observable
final class AppModel {
    private let store: SettingsStore
    private let historyStore: HistoryStore
    private var monitorTask: Task<Void, Never>?

    // MARK: State

    var settings: AppSettings
    var disk: DiskStats
    var caches: [CacheEntry] = []
    var worktreeScan: WorktreeScan = WorktreeScan(worktrees: [], totalBytes: 0, reclaimableBytes: 0)
    var quickClean: QuickCleanReport = QuickCleanReport(items: [], totalBytes: 0, localSnapshotCount: 0, localSnapshots: [], dockerAvailable: false)
    var history: [HistoryRun] = []
    var historyTotals = HistoryTotals(runs: 0, itemsRemoved: 0, bytesReclaimed: 0)
    /// UI-only: the ids of the History rows expanded in place.
    var historyExpanded: Set<String> = []
    var localSnapshots: [String] = []

    var isScanningCaches = false
    var isScanningWorktrees = false
    var lastScanAt: Date?
    var statusMessage: String?

    var selectedQuickIDs: Set<String> = []
    var selectedCacheIDs: Set<String> = []

    /// UI-only: the last completed quick clean, printed as the ledger receipt line.
    var lastReceipt: LedgerReceipt?

    /// The live Reclaim Progress panel: per-item status, streaming output, running total
    /// and cancel. Fake mode drives it with simulated steps that touch nothing.
    let reclaim: ReclaimQueue

    /// True while a single-item action (a lone cache or worktree) is in flight.
    private var isCleaningItem = false

    var explorerPath: String = FSPath.home
    var explorerNodes: [ExplorerNode] = []
    var explorerLoading = false

    /// Set by the AppDelegate to keep the menu-bar title in sync.
    var onStatusTitleChanged: ((String) -> Void)?

    private var previousFreeBytes: Int64?

    init(store: SettingsStore = SettingsStore(), historyStore: HistoryStore = HistoryStore()) {
        self.store = store
        self.historyStore = historyStore
        self.settings = store.settings
        self.disk = DiskMonitor.stats()
        self.explorerPath = FSPath.home
        self.reclaim = ReclaimQueue(
            stepper: AppEnvironment.isFake ? FakeReclaimStepper() : LiveReclaimStepper(),
            history: historyStore
        )
    }

    /// The file the History tab lists. Read-only from the UI: nothing in the window ever
    /// writes or clears it — only a reclaim run appends, through `ReclaimEngine`.
    var historyFileURL: URL { historyStore.fileURL }

    // MARK: - Menu title

    var menuBarTitle: String {
        ByteFormat.string(disk.freeBytes) + " free"
    }

    /// True while any scanner or measurement is in flight. Drives the status bar and
    /// the `--screenshot` renderer's settle check.
    var isBusy: Bool {
        isScanningCaches || isScanningWorktrees || isReclaiming || explorerLoading
    }

    /// True while the live panel is running a batch or a single-item clean is in flight.
    var isReclaiming: Bool { reclaim.isRunning || isCleaningItem }

    var isLowSpace: Bool { disk.freeBytes > 0 && disk.freeBytes < settings.alertThresholdBytes }

    // MARK: - Monitoring

    func startMonitoring() {
        monitorTask?.cancel()
        monitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.tick()
                let interval = max(10, self.settings.pollIntervalSeconds)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    private func tick() async {
        let stats = DiskMonitor.stats()
        disk = stats
        onStatusTitleChanged?(menuBarTitle)
        Notifier.evaluate(disk: stats, thresholdBytes: settings.alertThresholdBytes)
    }

    // MARK: - Scanning

    func refreshAll() async {
        await tick()
        localSnapshots = AppEnvironment.isFake ? Fake.localSnapshots : await DiskMonitor.localSnapshots()
        async let caches: () = refreshCaches()
        async let worktrees: () = refreshWorktrees()
        _ = await (caches, worktrees)
        await reloadHistory()
        lastScanAt = Date()
    }

    func refreshCaches() async {
        isScanningCaches = true
        defer { isScanningCaches = false }
        let entries = await CacheScanner.scan(
            options: .init(
                includeGeneric: settings.includeGenericCacheBreakdown,
                genericLimit: settings.genericCacheLimit,
                preferTrashOverCommands: settings.preferTrashOverCommands
            )
        )
        caches = entries
        rebuildQuickClean()
        statusMessage = "Scanned \(entries.count) cache entries."
    }

    func refreshWorktrees() async {
        isScanningWorktrees = true
        defer { isScanningWorktrees = false }
        let scan = await WorktreeService.scan(
            options: .init(roots: settings.expandedScanRoots, staleDays: settings.staleDays)
        )
        worktreeScan = scan
        rebuildQuickClean()
        statusMessage = "Found \(scan.worktrees.count) worktrees (\(scan.safeCount) safe)."
    }

    func rebuildQuickClean() {
        quickClean = QuickClean.build(
            caches: caches,
            worktrees: worktreeScan.worktrees,
            localSnapshots: localSnapshots,
            preferTrashOverCommands: settings.preferTrashOverCommands
        )
        // Pre-check every safe item, as specified.
        selectedQuickIDs = Set(quickClean.items.map(\.id))
    }

    func reloadHistory() async {
        history = await historyStore.read()
        historyTotals = await historyStore.totals()
    }

    // MARK: - Reclaiming

    var quickCleanSelection: [QuickCleanItem] {
        quickClean.items.filter { selectedQuickIDs.contains($0.id) }
    }

    var selectedBytes: Int64 { quickCleanSelection.reduce(0) { $0 + $1.bytes } }

    /// Opens the live Reclaim Progress panel and runs the selection through it.
    /// Non-blocking: the run happens in its own task and the panel reports it live.
    func reclaimSelected() {
        let items = quickCleanSelection
        guard !items.isEmpty, !isReclaiming else { return }
        previousFreeBytes = disk.freeBytes
        lastReceipt = nil
        statusMessage = "Reclaiming \(items.count) entries ···"
        reclaim.start(items: items) { [weak self] outcome in
            self?.noteReclaimFinished(outcome)
        }
    }

    /// Bookkeeping the Clean tab used to do inline, now done by the panel's run.
    private func noteReclaimFinished(_ outcome: ReclaimOutcome) {
        statusMessage = "Reclaimed \(ByteFormat.string(outcome.bestEffortBytes)) — \(outcome.succeeded) ok, \(outcome.failed) failed."
        // Same receipt the panel prints, skipped count included.
        lastReceipt = reclaim.receipt
            ?? LedgerReceipt(bytes: outcome.bestEffortBytes, entries: outcome.removals.count, at: Date())
    }

    /// Closes the panel and returns to a refreshed Clean tab.
    func dismissReclaim() async {
        reclaim.dismiss()
        await tick()
        await refreshCaches()
        await refreshWorktrees()
        await reloadHistory()
    }

    /// Clean a single cache entry (used from the Caches tab for `review` items).
    func cleanCache(_ entry: CacheEntry) async {
        let item = QuickCleanItem(
            id: "manual:cache:\(entry.id)",
            kind: .cache,
            name: entry.name,
            path: entry.path,
            paths: entry.paths.filter { FSPath.exists($0) },
            bytes: entry.reclaimableBytes,
            detail: entry.note ?? "",
            command: (settings.preferTrashOverCommands ? nil : entry.cleanCommand),
            requiresDaemon: entry.requiresDaemon
        )
        isCleaningItem = true
        defer { isCleaningItem = false }
        let outcome = await ReclaimEngine.execute(items: [item], history: historyStore)
        statusMessage = outcome.succeeded > 0
            ? "Cleaned \(entry.name)."
            : "Could not clean \(entry.name): \(outcome.removals.first?.error ?? "unknown error")"
        await refreshCaches()
        await reloadHistory()
    }

    func removeWorktree(_ worktree: WorktreeInfo) async {
        isCleaningItem = true
        defer { isCleaningItem = false }
        let result = await WorktreeService.remove(worktree: worktree.path, in: worktree.repo)
        switch result {
        case .success(let bytes):
            statusMessage = "Moved \((worktree.path as NSString).lastPathComponent) to the Trash (\(ByteFormat.string(bytes)))."
            _ = await historyStore.append(
                items: [HistoryRemoval(id: "manual:worktree:\(worktree.path)", name: worktree.branch, path: worktree.path, bytes: bytes, method: "trashed, then git worktree prune", ok: true, error: nil)],
                bytesClaimed: bytes,
                bytesMeasured: bytes,
                freeBefore: disk.freeBytes,
                freeAfter: DiskMonitor.stats().freeBytes
            )
        case .failure(let error):
            statusMessage = "Could not remove worktree: \(error.localizedDescription)"
        }
        await refreshWorktrees()
        await reloadHistory()
    }

    // MARK: - Explorer

    func explorerOpen(_ path: String) async {
        explorerLoading = true
        defer { explorerLoading = false }
        let expanded = FSPath.expand(path)
        explorerPath = expanded
        explorerNodes = await ExplorerService.children(of: expanded)
    }

    func explorerRefresh() async {
        await ExplorerCache.shared.invalidate(explorerPath)
        await explorerOpen(explorerPath)
    }

    func explorerUp() async {
        let parent = (explorerPath as NSString).deletingLastPathComponent
        guard !parent.isEmpty, parent != explorerPath else { return }
        await explorerOpen(parent)
    }

    func explorerTrash(_ node: ExplorerNode) async {
        do {
            try Trash.move(node.path)
            statusMessage = "Moved \(node.name) to the Trash."
            await ExplorerCache.shared.invalidate((node.path as NSString).deletingLastPathComponent)
            await explorerRefresh()
            await tick()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    // MARK: - Settings

    func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        store.update(mutate)
        settings = store.settings
    }
}
