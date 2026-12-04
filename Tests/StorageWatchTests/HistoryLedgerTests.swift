import Foundation
import Testing
@testable import StorageWatch

/// The History tab's view-model: header arithmetic, row mapping, method stamps and the
/// tolerant decode that keeps older or partial log lines readable. Every file used here is
/// a scratch one — the real log is never opened.
struct HistoryLedgerTests {
    private let gb: Int64 = 1_000_000_000
    private let mb: Int64 = 1_000_000
    /// 2026-12-04T14:29:00Z, the stamp the ledger prints for the sample rows.
    private let stamp: TimeInterval = 1_796_394_540

    private func run(
        at seconds: TimeInterval,
        items: [HistoryRemoval] = [],
        claimed: Int64,
        measured: Int64? = nil,
        freeBefore: Int64? = nil,
        freeAfter: Int64? = nil
    ) -> HistoryRun {
        HistoryRun(
            timestamp: Date(timeIntervalSince1970: seconds),
            items: items,
            bytesClaimed: claimed,
            bytesMeasured: measured,
            freeBefore: freeBefore,
            freeAfter: freeAfter
        )
    }

    private func item(
        _ name: String,
        _ bytes: Int64,
        method: String,
        ok: Bool = true,
        error: String? = nil
    ) -> HistoryRemoval {
        HistoryRemoval(id: name, name: name, path: "/tmp/\(name)", bytes: bytes, method: method, ok: ok, error: error)
    }

    // MARK: - Header

    @Test("the header prefers the measured delta and averages it per run")
    func summaryMaths() async throws {
        let runs = [
            run(at: 1_700_000_000, claimed: 10 * gb, measured: 9 * gb),
            run(at: 1_700_100_000, claimed: 4 * gb, measured: nil),
            run(at: 1_700_200_000, claimed: 7 * gb, measured: 0),
        ]
        let summary = HistoryLedger.summary(of: runs)
        // 9 (measured) + 4 (claimed, nothing measured) + 0 (measured, even at zero).
        #expect(summary.totalBytes == 13 * gb)
        #expect(summary.averageBytes == 13 * gb / 3)
        #expect(summary.runCount == 3)
        #expect(summary.heading == "HISTORY — 3 RUNS")
        #expect(summary.subline?.contains("per run · last ") == true)

        // The same preference HistoryStore.totals() applies, so the two figures agree.
        let store = HistoryStore.temporary()
        defer { Task { await store.clear() } }
        #expect(await store.write(runs))
        #expect(await store.totals().bytesReclaimed == summary.totalBytes)
    }

    @Test("an empty log drives the empty state")
    func emptyState() {
        let summary = HistoryLedger.summary(of: [])
        #expect(summary.isEmpty)
        #expect(summary.totalBytes == 0)
        #expect(summary.averageBytes == 0)
        #expect(summary.lastStamp == nil)
        #expect(summary.subline == nil)
        #expect(summary.heading == "HISTORY — 0 RUNS")
        #expect(HistoryLedger.rows(of: []).isEmpty)
    }

    @Test("one run reads as one run, not one runs")
    func singularForms() throws {
        let single = run(at: stamp, items: [item("uv", 1 * mb, method: "uv cache clean")], claimed: 1 * mb)
        #expect(HistoryLedger.summary(of: [single]).heading == "HISTORY — 1 RUN")
        #expect(try #require(HistoryLedger.rows(of: [single]).first).itemsText == "1 item")
    }

    // MARK: - Rows

    @Test("rows sort newest first and size against the largest run")
    func orderingAndShares() throws {
        let runs = [
            // oldest, but the only one with both free stamps
            run(at: 1_700_000_000, claimed: 5 * gb, measured: 5 * gb, freeBefore: 2 * gb, freeAfter: 7 * gb),
            // newest, and the largest
            run(at: 1_700_300_000, claimed: 20 * gb, measured: 10 * gb),
            run(at: 1_700_100_000, claimed: 2_500 * mb),
        ]
        let rows = HistoryLedger.rows(of: runs)
        #expect(rows.map(\.reclaimedBytes) == [10 * gb, 2_500 * mb, 5 * gb])
        // Shares are relative to the largest run.
        #expect(rows[0].share == 1)
        #expect(rows[1].share == 0.25)
        #expect(rows[2].share == 0.5)
        // Only a run with both stamps prints the free line.
        #expect(rows[2].freeLine == "free 2.0 GB → 7.0 GB")
        #expect(rows[0].freeLine == nil)
        // Stamps are ISO-style, never locale-dependent.
        #expect(rows[0].dateStamp.count == 10)
        #expect(rows[0].clockStamp.count == 5)
        #expect(rows[0].stamp == "\(rows[0].dateStamp) · \(rows[0].clockStamp)")
    }

    @Test("a run that reclaimed nothing prints +0 B and is never a failure")
    func zeroReclaimedRun() throws {
        let runs = [
            run(at: 1_700_000_000, items: [item("pip cache", 0, method: "pip cache purge")], claimed: 0),
            run(at: 1_700_100_000, items: [item("uv", 8 * gb, method: "uv cache clean")], claimed: 8 * gb),
        ]
        let rows = HistoryLedger.rows(of: runs)
        let empty = try #require(rows.last)
        #expect(empty.reclaimsNothing)
        #expect(empty.deltaText.trimmingCharacters(in: .whitespaces) == "+0 B")
        #expect(empty.failedCount == 0)
        #expect(!empty.hasFailures)
        // Nothing failed, so the row keeps a zero-width rule instead of a warning.
        #expect(empty.share == 0)
        #expect(empty.items.first?.failure == nil)

        let big = try #require(rows.first)
        #expect(!big.reclaimsNothing)
        #expect(big.deltaText.trimmingCharacters(in: .whitespaces) == "+8.0 GB")
    }

    @Test("a failed item carries a one-line reason and the run counts it")
    func failedItemRow() throws {
        let runs = [
            run(
                at: 1_700_000_000,
                items: [
                    item("uv", 7 * gb, method: "uv cache clean"),
                    item(
                        "Docker dangling images", 0, method: "docker prune", ok: false,
                        error: "Cannot connect to the daemon\nat unix:///var/run/docker.sock"
                    ),
                ],
                claimed: 10 * gb,
                measured: 7 * gb
            )
        ]
        let row = try #require(HistoryLedger.rows(of: runs).first)
        #expect(row.failedCount == 1)
        #expect(row.hasFailures)
        #expect(row.itemsText == "2 items")
        let failed = try #require(row.items.last)
        #expect(failed.failed)
        // Newlines collapse: the reason has to fit on one ledger line.
        #expect(failed.failure == "Cannot connect to the daemon at unix:///var/run/docker.sock")
        #expect(failed.bytesText.trimmingCharacters(in: .whitespaces) == "0 B")
        #expect(failed.methodStamp == "cmd")
        let ok = try #require(row.items.first)
        #expect(ok.failure == nil)
        #expect(!ok.failed)
        #expect(ok.bytesText.trimmingCharacters(in: .whitespaces) == "7.0 GB")
    }

    @Test("method stamps split maintainer commands from Trash moves")
    func methodStamps() {
        #expect(HistoryLedger.methodStamp("uv cache clean") == "cmd")
        #expect(HistoryLedger.methodStamp("docker prune") == "cmd")
        #expect(HistoryLedger.methodStamp("moved to Trash") == "trash")
        #expect(HistoryLedger.methodStamp("trashed, then git worktree prune") == "trash")
        #expect(HistoryLedger.methodStamp("Move to Trash: /tmp/x") == "trash")
        // A partial line with no method at all is neither, so it prints an em dash.
        #expect(HistoryLedger.methodStamp("  ") == "—")
    }

    @Test("identical runs still get distinct rows to expand")
    func distinctRowIdentity() throws {
        let a = run(at: 1_700_000_000, items: [item("x", 1, method: "moved to Trash")], claimed: 1)
        let rows = HistoryLedger.rows(of: [a, a, a])
        #expect(rows.count == 3)
        #expect(Set(rows.map(\.id)).count == 3)
        // Item rows inherit their run's identity, so they stay unique too.
        #expect(Set(rows.flatMap(\.items).map(\.id)).count == 3)
    }

    // MARK: - Tolerant decode

    @Test("a partial history line still decodes")
    func partialLine() throws {
        // An older line: no `bytesClaimed`, and an item without `id`, `method` or `ok`.
        let json = """
        {"timestamp":"2026-12-04T14:29:00Z","items":[{"name":"uv cache","bytes":5000}]}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder.settingsDecoding.decode(HistoryRun.self, from: json)
        #expect(decoded.timestamp.timeIntervalSince1970 == stamp)
        // With no claimed total, the items are the only evidence of what the run meant to free.
        #expect(decoded.bytesClaimed == 5_000)
        #expect(decoded.bytesMeasured == nil)
        #expect(decoded.freeBefore == nil)
        #expect(decoded.itemCount == 1)
        // A removal that never recorded a failure is a success.
        #expect(decoded.items[0].ok)
        #expect(decoded.items[0].method.isEmpty)
        #expect(decoded.items[0].error == nil)
        // Identity falls back to the path, then the name.
        #expect(decoded.items[0].id == "uv cache")
        #expect(!HistoryLedger.isUndated(decoded.timestamp))

        // A run with no timestamp at all still loads, and reads as undated.
        let undated = try JSONDecoder.settingsDecoding.decode(
            HistoryRun.self,
            from: Data(#"{"bytesClaimed":123,"items":[]}"#.utf8)
        )
        #expect(undated.bytesClaimed == 123)
        #expect(HistoryLedger.isUndated(undated.timestamp))
        let row = try #require(HistoryLedger.rows(of: [undated]).first)
        #expect(row.dateStamp == "undated")
        #expect(row.clockStamp == "--:--")
        #expect(row.deltaText.trimmingCharacters(in: .whitespaces) == "+123 B")
        // Undated runs sort last, under the dated ones.
        let mixed = HistoryLedger.rows(of: [undated, run(at: stamp, claimed: 1 * mb)])
        #expect(mixed.count == 2)
        #expect(mixed.last?.dateStamp == "undated")
    }

    @Test("wrong types and epoch stamps decode instead of hiding the log")
    func oddShapes() throws {
        // Epoch seconds, which is how the first builds stamped runs.
        let epoch = try JSONDecoder.settingsDecoding.decode(
            HistoryRun.self,
            from: Data(#"{"timestamp":1700000000,"bytesClaimed":7}"#.utf8)
        )
        #expect(epoch.timestamp == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(!HistoryLedger.isUndated(epoch.timestamp))

        // A field of the wrong type reads as missing, not as a broken file.
        let odd = try JSONDecoder.settingsDecoding.decode(
            HistoryRun.self,
            from: Data(#"{"timestamp":"nope","items":"broken","bytesClaimed":"lots","freeAfter":null}"#.utf8)
        )
        #expect(HistoryLedger.isUndated(odd.timestamp))
        #expect(odd.items.isEmpty)
        #expect(odd.bytesClaimed == 0)
        #expect(odd.freeAfter == nil)

        // An item that is not an object is dropped, the run survives.
        let lopsided = try JSONDecoder.settingsDecoding.decode(
            HistoryRun.self,
            from: Data(#"{"timestamp":1700000000,"bytesClaimed":9,"items":[42,{"name":"ok"}]}"#.utf8)
        )
        #expect(lopsided.items.isEmpty)
        #expect(lopsided.bytesClaimed == 9)

        // An object that is not a run at all still fails, so junk is skipped, not shown.
        #expect(throws: (any Error).self) {
            _ = try JSONDecoder.settingsDecoding.decode(HistoryRun.self, from: Data(#"{"unrelated":true}"#.utf8))
        }
    }

    @Test("one unreadable record does not hide the rest of the log")
    func storeSkipsBadRecords() async throws {
        let box = try TempBox("history-tolerant")
        defer { box.removeAll() }
        let store = HistoryStore(fileURL: URL(fileURLWithPath: box.path).appendingPathComponent("history.json"))
        try Data("""
        [
          {"timestamp":"2026-12-04T14:29:00Z","bytesClaimed":10},
          "a stray string",
          {"unrelated":true}
        ]
        """.utf8).write(to: store.fileURL)
        let runs = await store.read()
        #expect(runs.count == 1)
        #expect(runs.first?.bytesClaimed == 10)
        #expect(await store.totals().runs == 1)
        #expect(HistoryLedger.rows(of: runs).first?.deltaText.trimmingCharacters(in: .whitespaces) == "+10 B")
    }

    @Test("newline-delimited history still loads line by line")
    func newlineDelimited() async throws {
        let box = try TempBox("history-ndjson")
        defer { box.removeAll() }
        let store = HistoryStore(fileURL: URL(fileURLWithPath: box.path).appendingPathComponent("history.json"))
        try Data("""
        {"timestamp":"2026-12-02T09:00:00Z","bytesClaimed":100}
        { this line is not json }
        {"timestamp":"2026-12-04T14:29:00Z","bytesClaimed":200}
        """.utf8).write(to: store.fileURL)
        let runs = await store.read()
        #expect(runs.map(\.bytesClaimed) == [100, 200])
        #expect(await store.totals().bytesReclaimed == 300)
    }

    @Test("the on-disk format is unchanged by tolerant decoding")
    func formatIsStable() throws {
        let encoder = JSONEncoder.settingsEncoding
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode([
            run(at: stamp, items: [item("uv", 5, method: "uv cache clean")], claimed: 5)
        ])
        let runs = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        // Exactly the keys the log has always carried — and nothing for the nil optionals.
        #expect(runs.first?.keys.sorted() == ["bytesClaimed", "items", "timestamp"])
        let items = try #require(runs.first?["items"] as? [[String: Any]])
        #expect(items.first?.keys.sorted() == ["bytes", "id", "method", "name", "ok", "path"])
        #expect(items.first?["bytes"] as? Int == 5)
        // And it round-trips back through the tolerant reader.
        let decoded = try JSONDecoder.settingsDecoding.decode([HistoryRun].self, from: data)
        #expect(HistoryLedger.reclaimedBytes(try #require(decoded.first)) == 5)
        #expect(decoded == [run(at: stamp, items: [item("uv", 5, method: "uv cache clean")], claimed: 5)])
    }

    // MARK: - Fake dataset

    @Test("the fake log seeds four runs, one with a failure and one empty")
    func fakeDataset() {
        let now = Date(timeIntervalSince1970: 1_764_900_000)
        let runs = Fake.history(now: now)
        let rows = HistoryLedger.rows(of: runs)
        #expect(rows.count == 4)
        #expect((rows.first?.reclaimedBytes ?? 0) > (rows.last?.reclaimedBytes ?? 0))
        // One run has a failed entry, one reclaimed nothing, one has no free stamps.
        #expect(rows.filter(\.hasFailures).count == 1)
        #expect(rows.filter(\.reclaimsNothing).count == 1)
        #expect(rows.filter { $0.freeLine == nil }.count == 1)
        #expect(Set(rows.map(\.id)).count == 4)

        let summary = HistoryLedger.summary(of: runs)
        #expect(summary.runCount == 4)
        // 9.64 + 14.4 + 2.9 + 0 GB, measured over claimed.
        #expect(summary.totalBytes == 26_940 * mb)
        #expect(summary.averageBytes == 6_735 * mb)
        #expect(
            summary.subline
                == "avg 6.7 GB per run · last \(Ledger.dayStamp(now.addingTimeInterval(-3 * 86_400)))"
        )
    }
}
