import Foundation

/// Append-only JSONL log of storage samples — the trend behind the History tab.
///
/// Layout: one record per line at
/// `~/Library/Application Support/StorageWatch/samples.jsonl`. JSONL (rather than the
/// history log's single JSON array) because a sample is written often and read as a
/// series: appending is one line, and a line cut off mid-write loses one sample instead of
/// the file. Writes are serialised on the actor and flushed atomically, so a crash cannot
/// leave a half-written file behind.
actor SampleStore {
    nonisolated static let fileName = "samples.jsonl"

    /// Samples older than this are dropped when a new one is appended (2 years).
    nonisolated static let retentionDays = 730
    nonisolated static var retentionWindow: TimeInterval { Double(retentionDays) * 86_400 }

    nonisolated let fileURL: URL
    private let fm = FileManager.default

    init(fileURL: URL = SampleStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    nonisolated static func defaultFileURL() -> URL {
        AppEnvironment.applicationSupportDir.appendingPathComponent(fileName)
    }

    /// A store backed by a scratch file (used by tests and by the fake-mode screenshot).
    nonisolated static func temporary() -> SampleStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("storagewatch-samples-\(UUID().uuidString)", isDirectory: true)
        return SampleStore(fileURL: dir.appendingPathComponent(fileName))
    }

    // MARK: - Reading

    /// Every readable sample, oldest first. Lines that are not JSON, not an object, or
    /// missing a stamp/figure are skipped rather than hiding the rest of the file.
    func read() -> [SampleRecord] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        return SampleStore.decode(data)
    }

    /// The newest sample's stamp — what the interval gate compares against.
    func newestDate() -> Date? {
        read().map(\.t).max()
    }

    func count() -> Int {
        read().count
    }

    // MARK: - Writing

    /// Appends one sample and applies retention. Returns false when the file could not be
    /// written; a failed append leaves the previous file untouched.
    @discardableResult
    func append(_ record: SampleRecord, now: Date = Date()) -> Bool {
        var records = read()
        records.append(record)
        return SampleStore.write(records, to: fileURL, trimmingTo: now)
    }

    func write(_ records: [SampleRecord], now: Date = Date()) -> Bool {
        SampleStore.write(records, to: fileURL, trimmingTo: now)
    }

    /// Drops samples outside the retention window, oldest-first input preserved.
    nonisolated static func retaining(_ records: [SampleRecord], now: Date, window: TimeInterval = retentionWindow) -> [SampleRecord] {
        let cutoff = now.addingTimeInterval(-window)
        return records.filter { $0.t >= cutoff }
    }

    /// Serialises samples as JSONL (one object per line, sorted by stamp).
    nonisolated static func encode(_ records: [SampleRecord]) -> Data {
        let encoder = JSONEncoder()
        return records
            .sorted { $0.t < $1.t }
            .compactMap { try? encoder.encode($0) }
            .reduce(into: Data()) { buffer, line in
                buffer.append(line)
                buffer.append(Data([0x0A]))
            }
    }

    /// Parses JSONL, and the single-array form a hand-edited file might carry.
    nonisolated static func decode(_ data: Data) -> [SampleRecord] {
        let decoder = JSONDecoder()
        if let records = decodeArray(data, decoder: decoder) { return records }
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return text
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                guard let raw = line.data(using: .utf8) else { return nil }
                return try? decoder.decode(SampleRecord.self, from: raw)
            }
            .sorted { $0.t < $1.t }
    }

    /// Writes the file, optionally trimming samples past the retention window first.
    @discardableResult
    nonisolated static func write(_ records: [SampleRecord], to url: URL, trimmingTo now: Date?, window: TimeInterval = retentionWindow) -> Bool {
        let kept = now.map { retaining(records, now: $0, window: window) } ?? records
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encode(kept).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// The single-array form, element by element so one bad object cannot hide the rest.
    nonisolated private static func decodeArray(_ data: Data, decoder: JSONDecoder) -> [SampleRecord]? {
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let elements = json as? [Any]
        else { return nil }
        return elements.compactMap { element in
            guard let object = element as? [String: Any],
                  let raw = try? JSONSerialization.data(withJSONObject: object)
            else { return nil }
            return try? decoder.decode(SampleRecord.self, from: raw)
        }
        .sorted { $0.t < $1.t }
    }

    /// Removes StorageWatch's own sample file. Test-only: it is never wired to a
    /// user-facing action.
    func clear() {
        try? fm.removeItem(at: fileURL)
    }
}

/// What one sample is made of: free space plus the size of every tracked item.
struct SampleInputs: Sendable, Equatable {
    var freeBytes: Int64
    var items: [String: Int64]
}

/// When a sample is due, and which items a sample carries.
///
/// Pure functions with no I/O, so the sampler's gates and the item identity rules are
/// unit-testable on their own.
enum SamplePolicy {
    /// True when a new sample should be taken: nothing has been sampled yet, or the newest
    /// sample is at least one interval old. Sampling `off` is never due.
    static func isDue(now: Date, newest: Date?, interval: SampleInterval) -> Bool {
        guard let seconds = interval.seconds else { return false }
        guard let newest else { return true }
        return now.timeIntervalSince(newest) >= seconds
    }

    /// The `items` map for one sample.
    ///
    /// Keys are the stable identities the later per-item graphs will be drawn from: every
    /// `CacheCatalog` entry id that exists and is non-empty, plus every *linked* worktree
    /// path (a main checkout is never reclaimed, so its size is not a trend). Zero-size and
    /// missing entries are skipped — they carry no signal and would only grow the file.
    /// Generic per-app cache entries are left out: their ids come and go with whatever
    /// happens to be in `~/Library/Caches`.
    static func items(caches: [CacheEntry], worktrees: [WorktreeInfo]) -> [String: Int64] {
        var out: [String: Int64] = [:]
        let catalogIDs = Set(CacheCatalog.definitions.map(\.id))
        for cache in caches where cache.exists && cache.bytes > 0 && cache.access == .ok && catalogIDs.contains(cache.id) {
            out[cache.id] = cache.bytes
        }
        for worktree in worktrees where !worktree.isMain && worktree.sizeBytes > 0 {
            out[worktree.path] = worktree.sizeBytes
        }
        return out
    }
}

/// Takes the samples.
///
/// One place decides *whether* to sample (the interval gate, the `off` switch, the
/// never-stack rule) and *what* to write. The GUI's launch, timer and reclaim triggers and
/// the CLI's `--sample-now` all come through here, so they cannot drift apart.
///
/// Main-actor-isolated like the rest of the GUI services: the numbers themselves are
/// collected by `source`, which the owner installs (the existing size scan in the app, a
/// stub in tests), so no measuring happens here and the UI is never blocked.
@MainActor
final class TrendSampler {
    /// Where the numbers for one sample come from. Returning nil means "skip this pass" —
    /// the app answers nil while a scan is already running, so a sample never stacks.
    var source: (@MainActor (SampleTrigger) async -> SampleInputs?)?
    /// Fired after a record lands, so the owner can show it without re-reading the file.
    var onSample: (@MainActor (SampleRecord) -> Void)?

    let store: SampleStore
    private(set) var interval: SampleInterval
    private(set) var isSampling = false

    init(store: SampleStore, interval: SampleInterval = .default) {
        self.store = store
        self.interval = interval
    }

    /// Keeps the gate in step with Settings.
    func update(interval: SampleInterval) {
        self.interval = interval
    }

    /// True when the newest sample is at least one interval old (and sampling is on).
    func isDue(now: Date = Date()) -> Bool {
        SamplePolicy.isDue(now: now, newest: latestStamp, interval: interval)
    }

    /// Newest stamp the sampler knows about, cached so the gate never re-reads the file.
    private var latestStamp: Date?

    /// Loads the newest stamp from disk (called once at startup).
    func prime() async {
        latestStamp = await store.newestDate()
    }

    /// Records one sample.
    ///
    /// - Parameter force: bypasses the interval gate. Used by `--sample-now` and by a
    ///   reclaim, which must be visible on the trend the moment it finishes.
    /// - Returns: the record written, or nil when the sample was skipped.
    @discardableResult
    func sample(trigger: SampleTrigger = .timer, force: Bool = false, now: Date = Date()) async -> SampleRecord? {
        // `off` stops every scheduled trigger. An explicit request (`--sample-now`) is not
        // scheduled, so it still runs.
        guard trigger == .cli || interval != .off else { return nil }
        guard !isSampling else { return nil }
        guard force || SamplePolicy.isDue(now: now, newest: latestStamp, interval: interval) else { return nil }
        guard let source else { return nil }

        isSampling = true
        defer { isSampling = false }
        guard let inputs = await source(trigger) else { return nil }
        let record = SampleRecord(t: now, free: inputs.freeBytes, items: inputs.items)
        guard await store.append(record, now: now) else { return nil }
        latestStamp = now
        onSample?(record)
        return record
    }
}
