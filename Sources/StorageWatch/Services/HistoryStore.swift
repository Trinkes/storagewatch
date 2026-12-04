import Foundation

/// Append-only JSON log of every reclaim run.
///
/// Layout: a single JSON array at
/// `~/Library/Application Support/StorageWatch/history.json`. Writes are
/// read-modify-write under a serial queue so concurrent runs cannot truncate the file.
actor HistoryStore {
    static let fileName = "history.json"

    nonisolated let fileURL: URL
    private let fm = FileManager.default

    init(fileURL: URL = HistoryStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    static func defaultFileURL() -> URL {
        AppEnvironment.applicationSupportDir.appendingPathComponent(fileName)
    }

    /// A store backed by a scratch file (used by tests).
    static func temporary() -> HistoryStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("storagewatch-history-\(UUID().uuidString)", isDirectory: true)
        return HistoryStore(fileURL: dir.appendingPathComponent(fileName))
    }

    // MARK: - Reading

    func read() -> [HistoryRun] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        if let runs = try? JSONDecoder.settingsDecoding.decode([HistoryRun].self, from: data) {
            return runs
        }
        // One bad record must not hide the rest of the log: decode the array element by
        // element and keep what is a run.
        if let runs = HistoryRun.decodeList(in: data) {
            return runs
        }
        // Tolerate a newline-delimited variant written by older builds.
        return data.linesDecoded()
    }

    func totals() -> HistoryTotals {
        let runs = read()
        let bytes = runs.reduce(Int64(0)) { partial, run in
            // Prefer the df delta when it was captured, otherwise the sum of item sizes.
            partial + (run.bytesMeasured ?? run.bytesClaimed)
        }
        let items = runs.reduce(0) { partial, run in partial + run.items.filter(\.ok).count }
        return HistoryTotals(runs: runs.count, itemsRemoved: items, bytesReclaimed: bytes)
    }

    // MARK: - Writing

    @discardableResult
    func append(_ run: HistoryRun) -> Bool {
        var runs = read()
        runs.append(run)
        return write(runs)
    }

    @discardableResult
    func append(items: [HistoryRemoval], bytesClaimed: Int64, bytesMeasured: Int64?, freeBefore: Int64?, freeAfter: Int64?, at date: Date = Date()) -> Bool {
        append(
            HistoryRun(
                timestamp: date,
                items: items,
                bytesClaimed: bytesClaimed,
                bytesMeasured: bytesMeasured,
                freeBefore: freeBefore,
                freeAfter: freeAfter
            )
        )
    }

    func write(_ runs: [HistoryRun]) -> Bool {
        do {
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder.settingsEncoding
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(runs)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Removes StorageWatch's own log file. Test-only: it is never wired to a user-facing
    /// action, and it is the only `removeItem` in the codebase — every deletion of user
    /// data goes through `Trash.move` (`FileManager.trashItem`).
    func clear() {
        try? fm.removeItem(at: fileURL)
    }
}

struct HistoryTotals: Codable, Sendable, Equatable {
    var runs: Int
    var itemsRemoved: Int
    var bytesReclaimed: Int64
}

extension HistoryRun {
    /// Decodes a whole history payload written as a JSON array, skipping elements that
    /// are not objects (a truncated tail, a stray value). Returns nil when the payload is
    /// not an array at all, so the caller can try the newline-delimited form.
    static func decodeList(in data: Data) -> [HistoryRun]? {
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let elements = json as? [Any]
        else { return nil }
        let decoder = JSONDecoder.settingsDecoding
        return elements.compactMap { element in
            guard let object = element as? [String: Any],
                  let raw = try? JSONSerialization.data(withJSONObject: object)
            else { return nil }
            return try? decoder.decode(HistoryRun.self, from: raw)
        }
    }
}

private extension Data {
    /// Fallback parser for newline-delimited JSON objects.
    func linesDecoded() -> [HistoryRun] {
        guard let text = String(data: self, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder.settingsDecoding
        return text
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                guard let data = line.data(using: .utf8) else { return nil }
                return try? decoder.decode(HistoryRun.self, from: data)
            }
    }
}
