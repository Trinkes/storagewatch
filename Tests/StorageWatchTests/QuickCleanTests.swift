import Foundation
import Testing
@testable import StorageWatch

/// Aggregation maths for the one-screen reclaim list.
struct QuickCleanTests {
    private func cache(
        id: String,
        bytes: Int64,
        safety: Safety = .safe,
        kind: CleanerKind = .trashPaths,
        exists: Bool = true,
        command: [String]? = nil
    ) -> CacheEntry {
        CacheEntry(
            id: id,
            name: "cache-\(id)",
            path: "/tmp/\(id)",
            paths: ["/tmp/\(id)"],
            bytes: bytes,
            safety: safety,
            lastModified: nil,
            cleanerKind: kind,
            cleanCommand: command,
            requiresDaemon: kind == .dockerPrune,
            exists: exists,
            note: nil
        )
    }

    private func worktree(
        path: String,
        bytes: Int64,
        verdict: WorktreeVerdict = .safe
    ) -> WorktreeInfo {
        WorktreeInfo(
            path: path,
            repo: "/repos/main",
            branch: "feature/\(path)",
            sizeBytes: bytes,
            dirty: false,
            merged: .merged,
            verdict: verdict,
            reason: "",
            idleDays: 30,
            locked: false,
            prunable: false,
            isMain: false,
            headCommitDate: nil
        )
    }

    @Test("totals add up across caches and safe worktrees")
    func totals() {
        let caches = [
            cache(id: "a", bytes: 5_000),
            cache(id: "b", bytes: 2_500),
            cache(id: "review-only", bytes: 9_000, safety: .review),
            cache(id: "gone", bytes: 8_000, exists: false),
            cache(id: "zero", bytes: 0),
        ]
        let worktrees = [
            worktree(path: "/wt/safe-1", bytes: 1_000),
            worktree(path: "/wt/safe-2", bytes: 1_500),
            worktree(path: "/wt/review", bytes: 50_000, verdict: .review),
            worktree(path: "/wt/main", bytes: 50_000, verdict: .keep),
        ]

        let report = QuickClean.build(caches: caches, worktrees: worktrees, localSnapshots: ["s1", "s2"])
        #expect(report.totalBytes == 5_000 + 2_500 + 1_000 + 1_500)
        #expect(report.items.count == 4)
        #expect(report.localSnapshotCount == 2)
        #expect(report.items.allSatisfy { $0.bytes > 0 })
        // Sorted largest first.
        #expect(report.items.map(\.bytes) == report.items.map(\.bytes).sorted(by: >))
        // Every item id is unique (the UI keys selections on it).
        #expect(Set(report.items.map(\.id)).count == report.items.count)
    }

    @Test("empty inputs produce an empty report")
    func empty() {
        let report = QuickClean.build(caches: [], worktrees: [], localSnapshots: [])
        #expect(report.items.isEmpty)
        #expect(report.totalBytes == 0)
        #expect(report.localSnapshotCount == 0)
    }

    @Test("the Trash entry is never offered for reclaim")
    func trashExcluded() {
        let report = QuickClean.build(
            caches: [cache(id: "trash", bytes: 7_000, kind: .trashFolder)],
            worktrees: [],
            localSnapshots: []
        )
        #expect(report.items.isEmpty)
        #expect(report.totalBytes == 0)
    }

    @Test("dangling images are offered only when bytes are known")
    func dockerTiers() {
        let known = QuickClean.build(
            caches: [cache(id: "docker-dangling", bytes: 4_000, kind: .dockerPrune, command: ["/usr/bin/docker", "image", "prune", "-f"])],
            worktrees: [],
            localSnapshots: []
        )
        #expect(known.totalBytes == 4_000)
        #expect(known.items.first?.kind == .docker)
        #expect(known.items.first?.requiresDaemon == true)

        let unknown = QuickClean.build(
            caches: [cache(id: "docker-dangling", bytes: 0, kind: .dockerPrune, exists: false)],
            worktrees: [],
            localSnapshots: []
        )
        #expect(unknown.items.isEmpty)
    }

    @Test("command cleaners are used unless the Trash policy is on")
    func commandPolicy() {
        let entry = cache(id: "uv", bytes: 1_000, kind: .command, command: ["/opt/homebrew/bin/uv", "cache", "clean"])

        let withCommand = QuickClean.build(caches: [entry], worktrees: [], localSnapshots: [])
        #expect(withCommand.items.first?.command != nil)
        #expect(withCommand.items.first?.willUseTrash == false)

        let trashOnly = QuickClean.build(
            caches: [entry], worktrees: [], localSnapshots: [], preferTrashOverCommands: true
        )
        #expect(trashOnly.items.first?.command == nil)
        #expect(trashOnly.items.first?.willUseTrash == true)
    }

    @Test("worktree items carry their repository for the prune step")
    func worktreeCarriesRepo() {
        let report = QuickClean.build(caches: [], worktrees: [worktree(path: "/wt/x", bytes: 10)], localSnapshots: [])
        let item = try? #require(report.items.first)
        #expect(item?.repo == "/repos/main")
        #expect(item?.paths == ["/wt/x"])
        #expect(item?.kind == .worktree)
    }
}

/// Reclaim bookkeeping: history round-trip and outcome arithmetic.
struct HistoryAndReclaimTests {
    @Test("history write/read round-trip preserves every field")
    func roundTrip() async throws {
        let store = HistoryStore.temporary()
        defer { Task { await store.clear() } }

        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let run = HistoryRun(
            timestamp: stamp,
            items: [
                HistoryRemoval(id: "a", name: "uv cache", path: "/tmp/uv", bytes: 5_000, method: "uv cache clean", ok: true, error: nil),
                HistoryRemoval(id: "b", name: "locked thing", path: "/tmp/x", bytes: 0, method: "move to Trash", ok: false, error: "Operation not permitted"),
            ],
            bytesClaimed: 5_000,
            bytesMeasured: 4_800,
            freeBefore: 100_000,
            freeAfter: 104_800
        )

        #expect(await store.append(run))
        let read = await store.read()
        #expect(read.count == 1)
        let decoded = try #require(read.first)
        #expect(decoded == run)
        #expect(decoded.timestamp == stamp)
        #expect(decoded.items.count == 2)
        #expect(decoded.items[1].error == "Operation not permitted")
        #expect(decoded.itemCount == 2)

        // Append-only: a second run keeps the first.
        #expect(await store.append(items: [
            HistoryRemoval(id: "c", name: "worktree", path: "/wt", bytes: 2_000, method: "trashed, then git worktree prune", ok: true, error: nil)
        ], bytesClaimed: 2_000, bytesMeasured: 2_000, freeBefore: nil, freeAfter: nil, at: stamp.addingTimeInterval(60)))
        let all = await store.read()
        #expect(all.count == 2)
        #expect(all[0].items[0].id == "a")

        let totals = await store.totals()
        #expect(totals.runs == 2)
        #expect(totals.bytesReclaimed == 4_800 + 2_000)
        #expect(totals.itemsRemoved == 2) // the failed item is not counted
    }

    @Test("an empty or unreadable history file decodes to nothing")
    func emptyHistory() async throws {
        let box = try TempBox("history")
        let store = HistoryStore(fileURL: URL(fileURLWithPath: box.path).appendingPathComponent("missing.json"))
        #expect(await store.read().isEmpty)
        #expect(await store.totals().runs == 0)

        let corrupt = HistoryStore(fileURL: URL(fileURLWithPath: box.path).appendingPathComponent("corrupt.json"))
        try Data("{ not json".utf8).write(to: corrupt.fileURL)
        #expect(await corrupt.read().isEmpty)
    }

    @Test("history survives a JSON re-encode cycle through the CLI encoder")
    func historyEncoding() throws {
        let box = try TempBox("history-encode")
        let url = URL(fileURLWithPath: box.path).appendingPathComponent("history.json")
        let runs = Fake.history()
        let data = try JSONEncoder.settingsEncoding.encode(runs)
        try data.write(to: url)
        let decoded = try JSONDecoder.settingsDecoding.decode([HistoryRun].self, from: Data(contentsOf: url))
        // ISO8601 drops sub-second precision, so compare the payload rather than the
        // exact timestamps.
        #expect(decoded.count == runs.count)
        #expect(decoded.first?.items.count == 2)
        #expect(decoded.map(\.bytesClaimed) == runs.map(\.bytesClaimed))
        #expect(decoded.first?.items.first?.method == "uv cache clean")
        #expect(abs((decoded.first?.timestamp.timeIntervalSince(runs[0].timestamp)) ?? 1) < 1)
    }

    @Test("reclaim outcome prefers the measured delta")
    func outcomeMaths() {
        let outcome = ReclaimOutcome(
            removals: [
                HistoryRemoval(id: "a", name: "a", path: nil, bytes: 10, method: "m", ok: true, error: nil),
                HistoryRemoval(id: "b", name: "b", path: nil, bytes: 0, method: "m", ok: false, error: "boom"),
            ],
            bytesClaimed: 10,
            freeBefore: 100,
            freeAfter: 140,
            bytesMeasured: 40
        )
        #expect(outcome.succeeded == 1)
        #expect(outcome.failed == 1)
        #expect(outcome.bestEffortBytes == 40)

        let unmeasured = ReclaimOutcome(removals: [], bytesClaimed: 7, freeBefore: nil, freeAfter: nil, bytesMeasured: 0)
        #expect(unmeasured.bestEffortBytes == 7)
    }
}

/// Subprocess plumbing: the timeout guarantee every scanner relies on.
struct ShellTests {
    @Test("a hanging subprocess is killed at its timeout")
    func timeout() async {
        let started = Date()
        let result = await Blocking.value {
            Shell.run("/bin/sleep", ["30"], timeout: 2)
        }
        let elapsed = Date().timeIntervalSince(started)
        #expect(result.timedOut)
        // Generous ceiling: the whole suite runs in parallel and spawns many subprocesses.
        #expect(elapsed < 12, "sleep should have been killed near its 2 s timeout, took \(elapsed) s")
    }

    @Test("stdout, stderr and exit codes are captured")
    func capture() {
        let ok = Shell.run("/bin/echo", ["hello"])
        #expect(ok.didSucceed)
        #expect(ok.trimmedOutput == "hello")

        let bad = Shell.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"])
        #expect(bad.exitCode == 3)
        #expect(bad.stdout.contains("out"))
        #expect(bad.trimmedError.contains("err"))
        #expect(!bad.didSucceed)
    }

    @Test("a missing binary is reported, not thrown")
    func missingBinary() {
        let result = Shell.run("/nonexistent/sw-test-binary", ["--version"])
        #expect(result.failedToLaunch)
        #expect(!result.didSucceed)
        let resolved = Tool.resolve("definitely-not-installed-sw")
        #expect(resolved == nil)
    }

    @Test("large output does not deadlock the pipes")
    func bigOutput() {
        let result = Shell.run("/bin/sh", ["-c", "for i in $(seq 1 20000); do echo line-$i; done"])
        #expect(result.didSucceed)
        #expect(result.stdout.split(separator: "\n").count == 20_000)
    }

    @Test("parallel fan-out respects the concurrency cap")
    func parallelBounded() async {
        let tracker = ConcurrencyTracker()
        let values = await Parallel.map(Array(0..<40), limit: 4) { index -> Int in
            let current = tracker.enter()
            try? await Task.sleep(for: .milliseconds(10))
            tracker.leave(current)
            return index * 2
        }
        #expect(values.count == 40)
        #expect(values == (0..<40).map { $0 * 2 })
        #expect(tracker.peak <= 4, "peak concurrency was \(tracker.peak)")
    }
}

private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private(set) var peak = 0

    func enter() -> Int {
        lock.lock()
        defer { lock.unlock() }
        active += 1
        peak = max(peak, active)
        return active
    }

    func leave(_ before: Int) {
        lock.lock()
        defer { lock.unlock() }
        active -= 1
    }
}
