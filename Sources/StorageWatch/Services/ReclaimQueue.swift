import Foundation
import Observation

/// One line of live command output, forwarded by a stepper while its command runs.
typealias ReclaimOutput = @Sendable (String) -> Void

/// Runs a single item's clean step.
///
/// `ReclaimEngine` stays the only place that deletes anything; the live panel drives the
/// same step one item at a time so it can report per-item status and stream output.
/// Fake mode swaps in `FakeReclaimStepper`, which touches nothing.
protocol ReclaimStepper: Sendable {
    /// True when the steps really change free space, i.e. when the run may measure the
    /// free-space delta for its receipt. Fake mode reports false so the printed total is
    /// the sum of what the queue actually reclaimed.
    var measuresDiskSpace: Bool { get }

    func perform(_ item: QuickCleanItem, emitting emit: @escaping ReclaimOutput) async -> HistoryRemoval
}

/// The real steps: maintainer commands and `FileManager.trashItem`, nothing else.
struct LiveReclaimStepper: ReclaimStepper {
    var measuresDiskSpace: Bool { true }

    func perform(_ item: QuickCleanItem, emitting emit: @escaping ReclaimOutput) async -> HistoryRemoval {
        await ReclaimEngine.perform(item, emitting: emit)
    }
}

/// Fake-mode steps: a short delay and synthetic output, no subprocesses and no deletes,
/// so the panel is demoable (and screenshotable) on any machine.
struct FakeReclaimStepper: ReclaimStepper {
    /// Wall time each simulated item takes (spec: 0.3–1 s).
    var delay: ClosedRange<Double> = 0.3...1.0
    /// Lines kept in the live sub-panel.
    static let outputWindow = 8

    var measuresDiskSpace: Bool { false }

    func perform(_ item: QuickCleanItem, emitting emit: @escaping ReclaimOutput) async -> HistoryRemoval {
        let lines = Self.output(for: item)
        let slice = max(0.02, Double.random(in: delay) / Double(max(lines.count, 1)))
        for line in lines {
            emit(line)
            try? await Task.sleep(for: .milliseconds(Int(slice * 1_000)))
        }
        return HistoryRemoval(
            id: item.id,
            name: item.name,
            path: item.path,
            bytes: item.bytes,
            method: item.command?.joined(separator: " ") ?? "moved to Trash",
            ok: true,
            error: nil
        )
    }

    /// Deterministic synthetic output for one item — also used to seed the
    /// `--screenshot reclaim` frame.
    static func output(for item: QuickCleanItem) -> [String] {
        let size = ByteFormat.string(item.bytes)
        let files = max(1, Int(item.bytes / 6_400_000))
        switch item.kind {
        case .docker:
            return [
                "$ docker image prune -f",
                "Total reclaimed space: \(size)",
            ]
        case .worktree:
            var lines = ["Move to Trash: \(item.path ?? "?")"]
            if let repo = item.repo { lines.append("git -C \(repo) worktree prune") }
            lines.append("pruned 1 worktree (\(size))")
            return lines
        case .cache:
            if let command = item.command, !command.isEmpty {
                return [
                    "$ \(command.joined(separator: " "))",
                    "Clearing \(item.path ?? "cache")",
                    "Removed \(files) files (\(size))",
                    "Done in \(String(format: "%.2f", Double(item.bytes % 900 + 100) / 100))s",
                ]
            }
            return [
                "Move to Trash: \(item.paths.joined(separator: ", "))",
                "Trashing \(files) paths",
                "Reclaimed \(size)",
            ]
        }
    }
}

/// Where one row of the live queue stands.
enum ReclaimRowStatus: String, Sendable, CaseIterable {
    case queued
    case running
    case done
    case failed
    case skipped

    /// The token printed in the ledger's status column.
    var label: String {
        switch self {
        case .queued: "queued"
        case .running: "running"
        case .done: "done"
        case .failed: "FAILED"
        case .skipped: "skipped"
        }
    }

    /// Lifecycle order the panel walks: queued → running → done/failed (or skipped).
    var isTerminal: Bool { self == .done || self == .failed || self == .skipped }
}

/// One item in the live queue.
struct ReclaimRow: Identifiable, Sendable {
    let item: QuickCleanItem
    var status: ReclaimRowStatus = .queued
    /// Bytes this item actually gave back (0 until it succeeds).
    var reclaimed: Int64 = 0
    /// One-line reason, for failures.
    var error: String?

    var id: String { item.id }

    /// The exact operation, printed as the row's sub-line once the item has started:
    /// the maintainer command (`uv cache clean`) or the Trash move.
    var operation: String {
        if let command = item.command, !command.isEmpty { return command.joined(separator: " ") }
        let paths = item.paths.isEmpty ? [item.path ?? "?"] : item.paths
        return "Move to Trash: \(paths.joined(separator: ", "))"
    }

    /// Status column text: `done +7.8 GB` / `FAILED <reason>` / the bare lifecycle word.
    var statusText: String {
        switch status {
        case .done: "done +\(ByteFormat.string(reclaimed))"
        case .failed: "FAILED \(error ?? "failed")"
        default: status.label
        }
    }
}

/// The state behind the live Reclaim Progress panel.
///
/// Items run strictly one after another (predictable, safe). Cancel finishes the item in
/// flight, skips the rest, and the panel then prints the receipt with what was actually
/// reclaimed. Nothing here blocks the window: the run is a single `Task`.
@MainActor
@Observable
final class ReclaimQueue {
    enum Phase: String, Sendable {
        case idle
        case running
        case finished
    }

    /// Lines kept in the live sub-panel (spec: last ~8).
    static let outputWindow = 8

    private(set) var rows: [ReclaimRow] = []
    private(set) var phase: Phase = .idle
    private(set) var startedAt = Date()
    private(set) var finishedAt: Date?
    private(set) var receipt: LedgerReceipt?
    private(set) var outcome: ReclaimOutcome?
    private(set) var liveOutput: [String] = []
    private(set) var liveTitle: String?
    private(set) var isCancelling = false
    /// True from the moment a run starts until the panel is dismissed.
    private(set) var active = false

    private var runTask: Task<Void, Never>?
    private var onFinish: (@MainActor (ReclaimOutcome) -> Void)?

    private let stepper: any ReclaimStepper
    private let history: HistoryStore
    private let diskMount: String
    /// Installed by the GUI so a finished run lands on the trend immediately (trigger 3).
    /// Weak: the queue is owned by the same model that owns the sampler.
    private weak var sampler: TrendSampler?

    init(
        stepper: any ReclaimStepper = LiveReclaimStepper(),
        history: HistoryStore = HistoryStore(),
        diskMount: String = DiskMonitor.defaultMount,
        sampler: TrendSampler? = nil
    ) {
        self.stepper = stepper
        self.history = history
        self.diskMount = diskMount
        self.sampler = sampler
    }

    // MARK: - Reading the run

    /// True while a real run is in flight. A seeded (frozen) demo reports false so the
    /// offscreen renderer's idle check can pass.
    var isRunning: Bool { runTask != nil }

    var total: Int { rows.count }
    var doneCount: Int { rows.filter { $0.status == .done }.count }
    var failedCount: Int { rows.filter { $0.status == .failed }.count }
    var skippedCount: Int { rows.filter { $0.status == .skipped }.count }
    var runningCount: Int { rows.filter { $0.status == .running }.count }
    var completedCount: Int { rows.filter(\.status.isTerminal).count }
    var failedRows: [ReclaimRow] { rows.filter { $0.status == .failed } }

    /// Running total reclaimed, updated as each item finishes.
    var reclaimedBytes: Int64 { rows.reduce(Int64(0)) { $0 + $1.reclaimed } }

    /// Bytes the queue set out to reclaim — the denominator beside the running total.
    var expectedBytes: Int64 { rows.reduce(Int64(0)) { $0 + $1.item.bytes } }

    var progress: Double { total == 0 ? 0 : Double(completedCount) / Double(total) }
    var progressLabel: String { "\(completedCount)/\(total)" }
    var headerStamp: String { "\(Ledger.dayStamp(startedAt)) \(Ledger.timeStamp(startedAt))" }

    // MARK: - Driving

    /// Opens the panel and runs `items` sequentially.
    func start(items: [QuickCleanItem], onFinish: (@MainActor (ReclaimOutcome) -> Void)? = nil) {
        guard runTask == nil, !items.isEmpty else { return }
        rows = items.map { ReclaimRow(item: $0) }
        phase = .running
        active = true
        isCancelling = false
        startedAt = Date()
        finishedAt = nil
        receipt = nil
        outcome = nil
        liveOutput = []
        liveTitle = nil
        self.onFinish = onFinish
        runTask = Task { [weak self] in
            await self?.run()
        }
    }

    /// Finishes the item in flight and skips everything still queued.
    func cancel() {
        guard isRunning, !isCancelling else { return }
        isCancelling = true
        for index in rows.indices where rows[index].status == .queued {
            rows[index].status = .skipped
        }
    }

    /// Closes the panel after the run is over.
    func dismiss() {
        guard phase != .running else { return }
        active = false
        rows = []
        liveOutput = []
        liveTitle = nil
        receipt = nil
        outcome = nil
        finishedAt = nil
        isCancelling = false
    }

    /// Awaits the run's task (used by tests and by anything that must observe the end).
    func waitForCompletion() async {
        guard let runTask else { return }
        await runTask.value
    }

    // MARK: - The run

    private func run() async {
        defer { runTask = nil }
        let freeBefore = stepper.measuresDiskSpace ? DiskMonitor.stats(mount: diskMount).freeBytes : nil
        var removals: [HistoryRemoval] = []
        var attempted: [QuickCleanItem] = []

        for index in rows.indices {
            if isCancelling || rows[index].status == .skipped {
                rows[index].status = .skipped
                continue
            }
            rows[index].status = .running
            liveTitle = rows[index].item.name
            liveOutput = []

            let removal = await step(rows[index].item)
            removals.append(removal)
            attempted.append(rows[index].item)

            if removal.ok {
                rows[index].status = .done
                rows[index].reclaimed = removal.bytes > 0 ? removal.bytes : rows[index].item.bytes
            } else {
                rows[index].status = .failed
                rows[index].reclaimed = 0
                rows[index].error = Self.oneLine(removal.error ?? "failed")
            }
        }

        let outcome = await ReclaimEngine.finalize(
            removals: removals,
            items: attempted,
            freeBefore: freeBefore,
            history: history,
            diskMount: diskMount,
            measureDelta: stepper.measuresDiskSpace
        )
        receipt = LedgerReceipt(
            bytes: outcome.bestEffortBytes,
            entries: removals.count,
            at: Date(),
            skipped: skippedCount
        )
        finishedAt = Date()
        phase = .finished
        onFinish?(outcome)
        // Trigger (3): a reclaim is the most interesting point on the trend, so it is
        // sampled the moment the run closes instead of waiting for the next tick. Forced,
        // because the drop happened now.
        if let sampler {
            await sampler.sample(trigger: .reclaim, force: true)
        }
    }

    /// Runs one step while streaming its output into the live sub-panel.
    private func step(_ item: QuickCleanItem) async -> HistoryRemoval {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        let emit: ReclaimOutput = { line in continuation.yield(line) }
        async let draining: Void = consume(stream)
        let removal = await stepper.perform(item, emitting: emit)
        continuation.finish()
        await draining
        return removal
    }

    private func consume(_ stream: AsyncStream<String>) async {
        for await line in stream {
            liveOutput.append(line)
            if liveOutput.count > Self.outputWindow {
                liveOutput.removeFirst(liveOutput.count - Self.outputWindow)
            }
        }
    }

    /// A failure reason must fit on one ledger line.
    private static func oneLine(_ text: String) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\r", with: " ")
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return collapsed.isEmpty ? "failed" : collapsed
    }

    // MARK: - Demo state

    /// Frozen mid-run state for `--screenshot reclaim`: three rows done, one running with
    /// its output already streamed, the rest queued. No task is started, so nothing moves
    /// and nothing is deleted.
    func seedDemoRun(items: [QuickCleanItem], at date: Date = Date()) {
        guard items.count >= 2 else { return }
        rows = items.map { ReclaimRow(item: $0) }
        let done = min(3, rows.count - 1)
        for index in 0..<done {
            rows[index].status = .done
            rows[index].reclaimed = rows[index].item.bytes
        }
        rows[done].status = .running
        liveTitle = rows[done].item.name
        liveOutput = Array(FakeReclaimStepper.output(for: rows[done].item).suffix(Self.outputWindow))
        startedAt = date
        finishedAt = nil
        receipt = nil
        outcome = nil
        isCancelling = false
        phase = .running
        active = true
    }
}
