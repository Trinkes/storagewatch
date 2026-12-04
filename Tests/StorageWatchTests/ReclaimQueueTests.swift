import Foundation
import Testing
@testable import StorageWatch

/// The live Reclaim Progress queue: row lifecycle and cancel semantics.
///
/// Hermetic — every step is driven by an injected stepper, so no subprocess runs, nothing
/// is measured on the real disk and nothing is trashed. `FakeReclaimStepper` is the very
/// one the GUI uses under `STORAGEWATCH_FAKE=1`, only with the delay shortened.
@MainActor
struct ReclaimQueueTests {
    private func item(_ id: String, bytes: Int64) -> QuickCleanItem {
        QuickCleanItem(
            id: "quick:cache:\(id)",
            kind: .cache,
            name: "cache-\(id)",
            path: "/tmp/storagewatch-test/\(id)",
            paths: ["/tmp/storagewatch-test/\(id)"],
            bytes: bytes,
            detail: "Move to Trash: /tmp/storagewatch-test/\(id)",
            command: nil,
            requiresDaemon: false
        )
    }

    /// Polls a condition on the main actor until it holds (the run is a task on the same
    /// actor, so yielding is all the waiting it needs).
    private func waitUntil(_ condition: () -> Bool) async {
        var ticks = 0
        while !condition(), ticks < 4_000 {
            ticks += 1
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("rows walk queued → running → done, printing `done +X` and the running total")
    func lifecycle() async throws {
        let history = HistoryStore.temporary()
        defer { Task { await history.clear() } }

        let queue = ReclaimQueue(stepper: FakeReclaimStepper(delay: 0.01...0.02), history: history)
        let items = [item("a", bytes: 5_000_000), item("b", bytes: 3_000_000), item("c", bytes: 1_000_000)]

        // Before a run: the panel is closed and there is nothing queued.
        #expect(queue.phase == .idle)
        #expect(!queue.active)
        #expect(queue.rows.isEmpty)

        queue.start(items: items)

        // The run is scheduled, not yet executing: every row is still `queued`.
        #expect(queue.active)
        #expect(queue.phase == .running)
        #expect(queue.isRunning)
        #expect(queue.rows.count == 3)
        #expect(queue.rows.allSatisfy { $0.status == .queued })
        #expect(queue.reclaimedBytes == 0)
        #expect(queue.progressLabel == "0/3")
        // The sub-line names the exact operation for each row.
        #expect(queue.rows[0].operation == "Move to Trash: /tmp/storagewatch-test/a")

        await queue.waitForCompletion()

        // Every row reached a terminal state, in order.
        #expect(queue.phase == .finished)
        #expect(!queue.isRunning)
        #expect(queue.rows.map(\.status) == [.done, .done, .done])
        #expect(queue.rows.map(\.reclaimed) == [5_000_000, 3_000_000, 1_000_000])
        #expect(queue.reclaimedBytes == 9_000_000)
        #expect(queue.completedCount == 3)
        #expect(queue.progress == 1.0)
        #expect(queue.progressLabel == "3/3")
        #expect(queue.rows[0].statusText == "done +5.0 MB")
        // The live sub-panel kept the tail of the last item's output, bounded to ~8 lines.
        #expect(!queue.liveOutput.isEmpty)
        #expect(queue.liveOutput.count <= ReclaimQueue.outputWindow)

        let receipt = try #require(queue.receipt)
        #expect(receipt.entries == 3)
        #expect(receipt.bytes == 9_000_000)
        #expect(receipt.skipped == 0)

        // The batch is recorded as one history run carrying every item.
        let runs = await history.read()
        #expect(runs.count == 1)
        #expect(runs.first?.items.count == 3)
        #expect(runs.first?.bytesClaimed == 9_000_000)
        // Fake steps delete nothing, so no free-space delta is claimed.
        #expect(runs.first?.bytesMeasured == nil)

        // Dismissing closes the panel and clears it.
        queue.dismiss()
        #expect(!queue.active)
        #expect(queue.rows.isEmpty)
    }

    @Test("a failed item prints FAILED with a one-line reason and is not counted")
    func failure() async throws {
        let history = HistoryStore.temporary()
        defer { Task { await history.clear() } }

        let stepper = ScriptedStepper(failures: ["quick:cache:b"])
        let queue = ReclaimQueue(stepper: stepper, history: history)
        queue.start(items: [item("a", bytes: 5_000_000), item("b", bytes: 3_000_000), item("c", bytes: 1_000_000)])
        await queue.waitForCompletion()

        #expect(queue.rows.map(\.status) == [.done, .failed, .done])
        // Multi-line tool output collapses onto one ledger line.
        #expect(queue.rows[1].error == "locked by another process (line 2 dropped)")
        #expect(queue.rows[1].statusText == "FAILED locked by another process (line 2 dropped)")
        #expect(queue.rows[1].reclaimed == 0)
        #expect(queue.reclaimedBytes == 6_000_000)
        #expect(queue.failedCount == 1)
        #expect(queue.failedRows.map(\.id) == ["quick:cache:b"])
        #expect(queue.receipt?.entries == 3)
        #expect(queue.receipt?.bytes == 6_000_000)
    }

    @Test("cancel finishes the running item, skips the rest and receipts the actual total")
    func cancelSkipsRemaining() async throws {
        let history = HistoryStore.temporary()
        defer { Task { await history.clear() } }

        let gate = Gate()
        let stepper = ScriptedStepper(gate: gate)
        let queue = ReclaimQueue(stepper: stepper, history: history)
        let items = (1...5).map { item("id-\($0)", bytes: Int64($0) * 1_000_000) }
        queue.start(items: items)

        // Cancel while the first item is still in flight.
        await waitUntil { queue.rows.first?.status == .running }
        #expect(queue.runningCount == 1)
        queue.cancel()
        #expect(queue.rows.dropFirst().allSatisfy { $0.status == .skipped })

        await gate.open()
        await queue.waitForCompletion()

        #expect(queue.phase == .finished)
        #expect(queue.rows.map(\.status) == [.done, .skipped, .skipped, .skipped, .skipped])
        #expect(queue.reclaimedBytes == 1_000_000)
        #expect(queue.skippedCount == 4)
        #expect(queue.doneCount == 1)
        // Only the item that actually ran was executed, and only it reaches the log.
        #expect(await stepper.performedIDs() == ["quick:cache:id-1"])
        let runs = await history.read()
        #expect(runs.first?.items.count == 1)

        // The receipt prints the actual reclaimed total and says what was skipped.
        let receipt = try #require(queue.receipt)
        #expect(receipt.entries == 1)
        #expect(receipt.bytes == 1_000_000)
        #expect(receipt.skipped == 4)
    }
}

/// The live panel's streaming hook: a maintainer command's output arrives line by line.
/// Hermetic — the "command" is `/bin/sh` printing two lines; nothing is deleted.
struct ReclaimStreamingTests {
    @Test("command output is forwarded as whole lines while the step runs")
    func streamsLines() async {
        let item = QuickCleanItem(
            id: "test:stream",
            kind: .cache,
            name: "streaming probe",
            path: "/tmp/storagewatch-test/stream",
            paths: [],
            bytes: 1_000_000,
            detail: "printf 'alpha\\nbeta gamma\\n'",
            command: ["/bin/sh", "-c", "printf 'alpha\\n'; printf 'beta gamma\\n'"],
            requiresDaemon: false
        )
        let box = LineBox()
        let removal = await ReclaimEngine.perform(item, emitting: { line in box.add(line) })

        #expect(removal.ok)
        #expect(removal.bytes == 1_000_000)
        // The echoed command line first, then the tool's own output, in order.
        #expect(box.lines.first == "$ /bin/sh -c printf 'alpha\\n'; printf 'beta gamma\\n'")
        #expect(box.lines.contains("alpha"))
        #expect(box.lines.contains("beta gamma"))
        #expect(box.lines.allSatisfy { !$0.isEmpty && !$0.contains("\n") })
    }

    /// Thread-safe collector for lines emitted off the main actor.
    private final class LineBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []

        func add(_ line: String) {
            lock.lock()
            storage.append(line)
            lock.unlock()
        }

        var lines: [String] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }
}

/// Runs each item instantly, or fails it, and can hold every step inside a gate so a test
/// can cancel mid-flight.
private actor ScriptedStepper: ReclaimStepper {
    nonisolated var measuresDiskSpace: Bool { false }

    private let failures: Set<String>
    private let gate: Gate?
    private var performed: [String] = []

    init(failures: Set<String> = [], gate: Gate? = nil) {
        self.failures = failures
        self.gate = gate
    }

    func perform(_ item: QuickCleanItem, emitting emit: @escaping ReclaimOutput) async -> HistoryRemoval {
        performed.append(item.id)
        emit("$ simulated \(item.name)")
        if let gate { await gate.wait() }
        if failures.contains(item.id) {
            return HistoryRemoval(
                id: item.id,
                name: item.name,
                path: item.path,
                bytes: 0,
                method: "simulated",
                ok: false,
                error: "locked by another process\n(line 2 dropped)"
            )
        }
        return HistoryRemoval(
            id: item.id,
            name: item.name,
            path: item.path,
            bytes: item.bytes,
            method: "simulated",
            ok: true,
            error: nil
        )
    }

    func performedIDs() -> [String] { performed }
}

/// A one-shot gate: steps wait inside it until a test opens it.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending { continuation.resume() }
    }
}
