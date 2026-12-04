import Foundation

/// View-model for the History tab: `HistoryRun` → the strings the ledger prints.
///
/// Pure mapping with no SwiftUI state, so the arithmetic behind the page (totals,
/// averages, shares, the measured-over-claimed preference, tolerant decode fallout) is
/// unit-testable on its own.
enum HistoryLedger {
    /// Bytes a run actually gave back: the `df` delta when the run captured one
    /// (`bytesMeasured`), otherwise what its items claimed (`bytesClaimed`).
    ///
    /// Measured wins because it is what the volume really gained — claimed sizes come from
    /// `du` before the delete and overstate the result (APFS clones, hard links, purgeable
    /// space). This is the same preference `HistoryStore.totals()` applies, so the History
    /// header and the Clean tab's "Reclaimed so far" figure always agree.
    static func reclaimedBytes(_ run: HistoryRun) -> Int64 {
        run.bytesMeasured ?? run.bytesClaimed
    }

    /// Header block figures for the whole log.
    static func summary(of runs: [HistoryRun]) -> HistorySummary {
        let total = runs.reduce(Int64(0)) { $0 + reclaimedBytes($1) }
        let average = runs.isEmpty ? 0 : total / Int64(runs.count)
        let last = runs.map(\.timestamp).max().map { isUndated($0) ? "undated" : Ledger.dayStamp($0) }
        return HistorySummary(
            runCount: runs.count,
            totalBytes: total,
            averageBytes: average,
            lastStamp: last
        )
    }

    /// One row per run, newest first, each sized against the largest run in the log.
    static func rows(of runs: [HistoryRun]) -> [HistoryRunRow] {
        let largest = runs.map { max(0, reclaimedBytes($0)) }.max() ?? 0
        let ordered = runs
            .enumerated()
            .sorted { lhs, rhs in
                if lhs.element.timestamp != rhs.element.timestamp {
                    return lhs.element.timestamp > rhs.element.timestamp
                }
                return lhs.offset < rhs.offset
            }
            .map { $0.element }
        let ids = uniqueIDs(of: ordered)
        return zip(ordered, ids).map { run, id in
            let reclaimed = reclaimedBytes(run)
            let failed = run.items.filter { !$0.ok }.count
            return HistoryRunRow(
                id: id,
                dateStamp: isUndated(run.timestamp) ? "undated" : Ledger.dayStamp(run.timestamp),
                clockStamp: isUndated(run.timestamp) ? "--:--" : Ledger.timeStamp(run.timestamp),
                itemsText: "\(run.itemCount) \(run.itemCount == 1 ? "item" : "items")",
                reclaimedBytes: reclaimed,
                deltaText: deltaText(reclaimed),
                freeLine: freeLine(run),
                share: largest > 0 ? Double(max(0, reclaimed)) / Double(largest) : 0,
                failedCount: failed,
                items: run.items.enumerated().map { position, item in
                    HistoryItemRow(
                        id: "\(id):\(position)",
                        name: item.name.isEmpty ? (item.path ?? "unnamed entry") : item.name,
                        bytesText: Ledger.size(item.bytes),
                        methodStamp: methodStamp(item.method),
                        failure: item.ok ? nil : oneLine(item.error)
                    )
                }
            )
        }
    }

    /// `+33.4 GB`, right-aligned in the ledger's 8-character size column. A run that gave
    /// nothing back prints `+0 B` — it is not a failure, so it never takes the accent.
    static func deltaText(_ bytes: Int64) -> String {
        bytes > 0 ? Ledger.pad("+\(ByteFormat.string(bytes))") : Ledger.pad("+0 B")
    }

    /// `free 6.1 → 39.5 GB`, printed only when both stamps exist.
    static func freeLine(_ run: HistoryRun) -> String? {
        guard let before = run.freeBefore, let after = run.freeAfter else { return nil }
        return "free \(ByteFormat.string(before)) → \(ByteFormat.string(after))"
    }

    /// The log stores the operation in prose ("uv cache clean", "moved to Trash",
    /// "trashed, then git worktree prune"). The sub-row only needs to say which path the
    /// item took: a maintainer command or a move to the Trash.
    static func methodStamp(_ method: String) -> String {
        let text = method.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return "—" }
        return text.lowercased().contains("trash") ? "trash" : "cmd"
    }

    /// A run with no readable stamp — an older or partial line that decoded anyway.
    static func isUndated(_ date: Date) -> Bool {
        date <= Date.distantPast.addingTimeInterval(1)
    }

    /// A failure reason has to fit on one ledger line.
    private static func oneLine(_ text: String?) -> String {
        let collapsed = (text ?? "")
            .replacingOccurrences(of: "\r", with: " ")
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return collapsed.isEmpty ? "failed" : collapsed
    }

    /// Row identities, made unique: two runs stamped in the same second with the same
    /// shape still need separate rows to expand, so a repeated identity is suffixed.
    private static func uniqueIDs(of runs: [HistoryRun]) -> [String] {
        var seen: [String: Int] = [:]
        return runs.map { run in
            let base = run.ledgerID
            let count = (seen[base] ?? 0) + 1
            seen[base] = count
            return count == 1 ? base : "\(base)#\(count)"
        }
    }
}

/// The History header: run count, total reclaimed, average per run and the last date.
struct HistorySummary: Sendable, Equatable {
    let runCount: Int
    let totalBytes: Int64
    let averageBytes: Int64
    let lastStamp: String?

    var isEmpty: Bool { runCount == 0 }

    /// `HISTORY — 4 RUNS`, the way a ledger page names its block.
    var heading: String { "HISTORY — \(runCount) RUN\(runCount == 1 ? "" : "S")" }

    /// `avg 6.7 GB per run · last 2026-12-04`, or nil when there is nothing to average.
    var subline: String? {
        guard let lastStamp else { return nil }
        return "avg \(ByteFormat.string(averageBytes)) per run · last \(lastStamp)"
    }
}

/// One cleaning run as the ledger prints it.
struct HistoryRunRow: Sendable, Equatable, Identifiable {
    let id: String
    let dateStamp: String
    let clockStamp: String
    let itemsText: String
    let reclaimedBytes: Int64
    let deltaText: String
    let freeLine: String?
    /// Width of the 2px rule under the row: this run's share of the largest run.
    let share: Double
    let failedCount: Int
    let items: [HistoryItemRow]

    /// Nothing came back — printed in secondary ink, never in the accent.
    var reclaimsNothing: Bool { reclaimedBytes <= 0 }

    /// `2026-12-04 · 14:29`
    var stamp: String { "\(dateStamp) · \(clockStamp)" }

    var hasFailures: Bool { failedCount > 0 }
}

/// One item inside an expanded run: name, bytes, method stamp, failure reason.
struct HistoryItemRow: Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let bytesText: String
    let methodStamp: String
    let failure: String?

    var failed: Bool { failure != nil }
}

extension HistoryRun {
    /// Row identity: two runs stamped in the same second (or two undated partial lines)
    /// still need distinct rows to expand.
    var ledgerID: String {
        "\(timestamp.timeIntervalSince1970)#\(items.count)"
    }
}
