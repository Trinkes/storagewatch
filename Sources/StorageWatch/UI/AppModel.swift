import Foundation
import Observation

/// Single source of truth for the GUI. All scanning is delegated to the same
/// services the CLI uses, so `--dump-json` and the window always agree.
@MainActor
@Observable
final class AppModel {
    private let store: SettingsStore
    private let historyStore: HistoryStore
    private let sampleStore: SampleStore
    private let onboarding: OnboardingStore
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
    /// The trend log, oldest first — what the History tab's TREND section plots.
    var samples: [SampleRecord] = []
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

    /// The trend sampler: free space plus every tracked item's size, once per interval.
    /// Its source is the existing size scan, so sampling never walks the disk twice.
    let sampler: TrendSampler

    /// True while a single-item action (a lone cache or worktree) is in flight.
    private var isCleaningItem = false

    var explorerPath: String = FSPath.home
    var explorerNodes: [ExplorerNode] = []
    var explorerLoading = false

    /// Set by the AppDelegate to keep the menu-bar item in step with the disk, the tier
    /// and the chosen style. Called on every poll and on every settings change.
    var onMenuBarChanged: (() -> Void)?

    private var previousFreeBytes: Int64?

    init(
        store: SettingsStore = SettingsStore(),
        historyStore: HistoryStore = HistoryStore(),
        sampleStore: SampleStore = SampleStore(),
        onboarding: OnboardingStore = OnboardingStore()
    ) {
        self.store = store
        self.historyStore = historyStore
        self.sampleStore = sampleStore
        self.onboarding = onboarding
        self.settings = store.settings
        self.disk = DiskMonitor.stats()
        self.explorerPath = FSPath.home
        // `store.settings` rather than `settings`: self is not fully initialised yet.
        self.sampler = TrendSampler(store: sampleStore, interval: store.settings.sampleInterval)
        self.reclaim = ReclaimQueue(
            stepper: AppEnvironment.isFake ? FakeReclaimStepper() : LiveReclaimStepper(),
            history: historyStore,
            sampler: sampler
        )
        // The sampler asks the model for numbers; the model answers from its own scans.
        sampler.source = { [weak self] trigger in await self?.collectSampleInputs(for: trigger) }
        sampler.onSample = { [weak self] record in self?.samples.append(record) }
    }

    /// The file the History tab lists. Read-only from the UI: nothing in the window ever
    /// writes or clears it — only a reclaim run appends, through `ReclaimEngine`.
    var historyFileURL: URL { historyStore.fileURL }

    /// The file the trend is stored in.
    var samplesFileURL: URL { sampleStore.fileURL }

    // MARK: - Access policy

    /// Which protected personal folders may be scanned, straight from Settings.
    var folderPolicy: ProtectedFolderPolicy { settings.folderPolicy }

    /// True until the user dismisses the first-launch line on the Clean tab.
    var showsOnboarding: Bool { !onboarding.hasSeenScanNotice }

    /// Dismisses the first-launch line for good.
    func dismissOnboarding() { onboarding.markScanNoticeSeen() }

    /// Turns one protected folder on or off and rescans what that changes, so enabling a
    /// folder shows its sizes immediately and disabling one hides them immediately.
    func setProtectedFolder(_ folder: ProtectedFolder, enabled: Bool) {
        updateSettings { settings in settings.setAllowed(folder, enabled) }
        Task {
            // Every listing taken under the old policy is now wrong in both directions: a
            // folder just switched off still shows sizes, one just switched on shows none.
            await ExplorerCache.shared.removeAll()
            await refreshAll()
            await explorerOpen(explorerPath)
        }
    }

    /// The Clean header's Trash line, built from the same scan as every other size on the
    /// tab — so it refreshes with the scan and never measures `~/.Trash` a second time.
    var trashRow: TrashRow {
        TrashRow.from(entry: caches.first(where: \.isTrash))
    }

    // MARK: - Menu bar

    /// The wide free-space title — what the `Text` style shows, unchanged from before the
    /// gauge existed.
    var menuBarTitle: String {
        ByteFormat.string(disk.freeBytes) + " free"
    }

    /// The gauge's fill: used share of the volume.
    var menuBarFraction: Double {
        MenuBarGauge.usedFraction(free: disk.freeBytes, total: disk.totalBytes)
    }

    /// The gauge's colour: the pressure tier, from free bytes, total and the alert threshold.
    var menuBarTier: GaugeTier {
        MenuBarGauge.tier(free: disk.freeBytes, total: disk.totalBytes, thresholdBytes: settings.alertThresholdBytes)
    }

    /// `91%` — the `Percent` style.
    var menuBarPercent: String {
        MenuBarGauge.percentTitle(free: disk.freeBytes, total: disk.totalBytes)
    }

    /// ` 41 GB` — the text the `Bar` style puts beside the glyph.
    var menuBarBarText: String {
        MenuBarGauge.barText(free: disk.freeBytes)
    }

    /// `41 GB` — the whole text the `Compact` style prints.
    var menuBarCompactFigure: String {
        MenuBarGauge.compactFigure(free: disk.freeBytes)
    }

    /// The `Compact` title: the free-space figure at the menu bar's own text size, in its own
    /// label colour until the alert tier turns the whole line vermilion.
    var menuBarCompactTitle: NSAttributedString {
        MenuBarGauge.compactTitle(free: disk.freeBytes, tier: menuBarTier)
    }

    /// The `Bar` title: the free-space figure in the menu bar's own label colour — the tier
    /// lives in the fill alone.
    var menuBarBarTitle: NSAttributedString {
        MenuBarGauge.barTitle(free: disk.freeBytes)
    }

    /// The free-space figure the current style prints, or nothing for the styles that print
    /// none. This is what the redraw gate watches, so a style's gate moves with exactly the
    /// text that style puts on screen.
    var menuBarFreeText: String {
        switch settings.menuBarStyle {
        case .compact: MenuBarGauge.compactFigure(free: disk.freeBytes)
        case .stack: MenuBarGauge.stackFigure(free: disk.freeBytes)
        case .bar: MenuBarGauge.barFigure(free: disk.freeBytes)
        case .disk, .text, .percent: ""
        }
    }

    /// Hover text with the exact figures, in every style.
    var menuBarTooltip: String {
        MenuBarGauge.tooltip(free: disk.freeBytes, total: disk.totalBytes)
    }

    /// The dropdown's first line: free / total / used %.
    var menuBarLine: String {
        MenuBarGauge.menuLine(free: disk.freeBytes, total: disk.totalBytes)
    }

    /// What the menu-bar redraw is gated on: the style, the tier and the rounded percent —
    /// plus the free-space figure for the styles that print it. A poll that moves the needle
    /// by a fifth of a point changes nothing here, so the item is never reassigned — and never
    /// flickers.
    var menuBarSignature: String {
        MenuBarGauge.signature(
            style: settings.menuBarStyle,
            tier: menuBarTier,
            percent: MenuBarGauge.usedPercent(free: disk.freeBytes, total: disk.totalBytes),
            freeText: menuBarFreeText
        )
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
            await sampler.prime()
            while !Task.isCancelled {
                await self.tick()
                // Trigger (2): the repeating timer. The gate is cheap (one cached stamp),
                // so this costs nothing until a sample is actually due.
                if self.sampler.isDue() {
                    await self.sampleTrend(trigger: .timer)
                }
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
        onMenuBarChanged?()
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
        await reloadSamples()
        lastScanAt = Date()
    }

    func refreshCaches() async {
        isScanningCaches = true
        defer { isScanningCaches = false }
        let entries = await CacheScanner.scan(
            options: .init(
                includeGeneric: settings.includeGenericCacheBreakdown,
                genericLimit: settings.genericCacheLimit,
                preferTrashOverCommands: settings.preferTrashOverCommands,
                folders: folderPolicy
            )
        )
        caches = entries
        lastScanAt = Date()
        rebuildQuickClean()
        statusMessage = scanSummary(entries)
    }

    /// How a cache scan is reported, with the refusals called out instead of hidden.
    private func scanSummary(_ entries: [CacheEntry]) -> String {
        let refused = entries.filter { $0.access == .denied }.count
        return refused == 0
            ? "Scanned \(entries.count) cache entries."
            : "Scanned \(entries.count) cache entries · \(refused) no access."
    }

    /// An explicit Rescan is the user asking again: forget the session's refusals so a
    /// folder that was just granted in System Settings is measured on this pass.
    func rescanCaches() async {
        ScanDenials.shared.clear()
        await refreshCaches()
    }

    func refreshWorktrees() async {
        isScanningWorktrees = true
        defer { isScanningWorktrees = false }
        let scan = await WorktreeService.scan(
            options: .init(
                roots: settings.expandedScanRoots,
                staleDays: settings.staleDays,
                folders: folderPolicy
            )
        )
        worktreeScan = scan
        rebuildQuickClean()
        statusMessage = "Found \(scan.worktrees.count) worktrees (\(scan.safeCount) safe)."
    }

    func rescanWorktrees() async {
        ScanDenials.shared.clear()
        await refreshWorktrees()
    }

    func rescanAll() async {
        ScanDenials.shared.clear()
        await refreshAll()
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

    func reloadSamples() async {
        samples = await sampleStore.read()
    }

    // MARK: - Trend sampling

    /// The free-space line for the History tab, in the theme's ink/vermilion decision
    /// already made per point. Recomputed from the loaded samples, never from the file.
    var trend: TrendChart {
        TrendSeries.chart(from: samples, thresholdBytes: settings.alertThresholdBytes)
    }

    /// Records one sample through the sampler (which owns the interval gate).
    func sampleTrend(trigger: SampleTrigger, force: Bool = false) async {
        await sampler.sample(trigger: trigger, force: force)
    }

    /// A sample taken within this many seconds of a scan rides on that scan instead of
    /// starting a second one — the trend is a background job and must never double the work
    /// the tabs are doing.
    private static let scanRideWindow: TimeInterval = 60

    /// Numbers for one sample, taken from the existing size scan — never an Explorer walk.
    ///
    /// A launch sample rides on the scan the app just did. Anything else re-measures, unless
    /// a scan finished inside the ride window — the trend must never double the work the tabs
    /// are doing. Returns nil while a scan is in flight, so sampling never stacks on one.
    func collectSampleInputs(for trigger: SampleTrigger) async -> SampleInputs? {
        guard !isScanningCaches, !isScanningWorktrees else { return nil }
        let rides = trigger == .launch || (lastScanAt.map { Date().timeIntervalSince($0) < Self.scanRideWindow } ?? false)
        if !rides {
            await tick()
            await refreshCaches()
            await refreshWorktrees()
        }
        guard !isScanningCaches, !isScanningWorktrees else { return nil }
        return SampleInputs(
            freeBytes: disk.freeBytes,
            items: SamplePolicy.items(caches: caches, worktrees: worktreeScan.worktrees)
        )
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
    ///
    /// Trigger (3) is wired inside `ReclaimQueue`, which hands the finished run to the
    /// sampler so the drop shows up on the trend immediately.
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
        await sampleTrend(trigger: .reclaim, force: true)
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
        await sampleTrend(trigger: .reclaim, force: true)
    }

    // MARK: - Explorer

    func explorerOpen(_ path: String) async {
        explorerLoading = true
        defer { explorerLoading = false }
        let expanded = FSPath.expand(path)
        explorerPath = expanded
        explorerNodes = await ExplorerService.children(of: expanded, folders: folderPolicy)
    }

    func explorerRefresh() async {
        await ExplorerCache.shared.invalidate(explorerPath)
        await explorerOpen(explorerPath)
    }

    /// Refresh in the Explorer is an explicit ask too: forget this session's refusals.
    func rescanExplorer() async {
        ScanDenials.shared.clear()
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

    /// Updates settings and keeps the services that read them in step.
    func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        store.update(mutate)
        settings = store.settings
        // The sampler gates on the interval, so it has to hear about the change.
        sampler.update(interval: settings.sampleInterval)
        // A different menu-bar style has to reach the status item immediately.
        onMenuBarChanged?()
    }
}
