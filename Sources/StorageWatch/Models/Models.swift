import Foundation

// MARK: - Safety tiers

enum Safety: String, Codable, Sendable, CaseIterable {
    case safe
    case review

    var label: String {
        switch self {
        case .safe: "Safe"
        case .review: "Review"
        }
    }
}

// MARK: - Disk

struct DiskStats: Codable, Sendable, Equatable {
    var totalBytes: Int64
    var freeBytes: Int64
    var purgeableBytes: Int64
    var volumeName: String
    var mountPoint: String
    var snapshotCount: Int

    var usedBytes: Int64 { max(0, totalBytes - freeBytes) }
    var usedFraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }

    /// The published schema names these `total` / `free` / `purgeable`.
    enum CodingKeys: String, CodingKey {
        case totalBytes = "total"
        case freeBytes = "free"
        case purgeableBytes = "purgeable"
        case volumeName
        case mountPoint
        case snapshotCount
    }
}

// MARK: - Caches

/// How an entry is reclaimed.
enum CleanerKind: String, Codable, Sendable {
    /// Runs the tool's own maintenance command (e.g. `uv cache clean`).
    case command
    /// Moves the listed paths to the Trash.
    case trashPaths
    /// Docker dangling images (needs the daemon).
    case dockerPrune
    /// Trash folder — the app only offers "Open Trash".
    case trashFolder
}

struct CacheEntry: Codable, Sendable, Identifiable, Equatable {
    var id: String
    var name: String
    /// Primary display path (fully expanded).
    var path: String
    /// Every expanded path that belongs to this entry.
    var paths: [String]
    var bytes: Int64
    var safety: Safety
    var lastModified: Date?
    var cleanerKind: CleanerKind
    /// Maintainer command, already resolved to an absolute path when available.
    var cleanCommand: [String]?
    var requiresDaemon: Bool
    var exists: Bool
    var note: String?
    /// Why the entry has no size when it should: refused by macOS, or not opted in.
    var access: AccessState = .ok

    /// Nothing may be reclaimed that was never measured: a `no access` or `off` row
    /// carries no trustworthy size, so it is never reclaimable.
    var reclaimableBytes: Int64 { exists && access == .ok ? bytes : 0 }
    var isDocker: Bool { cleanerKind == .dockerPrune }
    var isTrash: Bool { cleanerKind == .trashFolder }

    /// Explicit encoding so the published schema always carries `lastModified`
    /// (as `null` for absent paths) — synthesized Codable drops nil optionals.
    enum CodingKeys: String, CodingKey {
        case id, name, path, paths, bytes, safety, lastModified, cleanerKind
        case cleanCommand, requiresDaemon, exists, note, access
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(path, forKey: .path)
        try container.encode(paths, forKey: .paths)
        try container.encode(bytes, forKey: .bytes)
        try container.encode(safety, forKey: .safety)
        try container.encode(lastModified, forKey: .lastModified)
        try container.encode(cleanerKind, forKey: .cleanerKind)
        try container.encode(cleanCommand, forKey: .cleanCommand)
        try container.encode(requiresDaemon, forKey: .requiresDaemon)
        try container.encode(exists, forKey: .exists)
        try container.encode(note, forKey: .note)
        try container.encode(access, forKey: .access)
    }
}

// MARK: - Worktrees

enum WorktreeVerdict: String, Codable, Sendable, CaseIterable {
    case safe
    case review
    case keep

    var label: String {
        switch self {
        case .safe: "SAFE"
        case .review: "REVIEW"
        case .keep: "KEEP"
        }
    }
}

enum MergedState: String, Codable, Sendable {
    case merged
    case squashMerged
    case unmerged
    case unknown

    var label: String {
        switch self {
        case .merged: "merged"
        case .squashMerged: "squash-merged"
        case .unmerged: "unmerged"
        case .unknown: "unknown"
        }
    }
}

struct WorktreeInfo: Codable, Sendable, Identifiable, Equatable {
    var path: String
    var repo: String
    var branch: String
    var sizeBytes: Int64
    var dirty: Bool
    var merged: MergedState
    var verdict: WorktreeVerdict
    var reason: String
    var idleDays: Double
    var locked: Bool
    var prunable: Bool
    var isMain: Bool
    var headCommitDate: Date?
    /// `no access` when macOS refused to measure the worktree, `off — enable` when it
    /// lives in a personal folder the user has not opted in to.
    var access: AccessState = .ok

    var id: String { path }

    /// Always emit every documented key, including `headCommitDate` as null.
    enum CodingKeys: String, CodingKey {
        case path, repo, branch, sizeBytes, dirty, merged, verdict, reason
        case idleDays, locked, prunable, isMain, headCommitDate, access
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        try container.encode(repo, forKey: .repo)
        try container.encode(branch, forKey: .branch)
        try container.encode(sizeBytes, forKey: .sizeBytes)
        try container.encode(dirty, forKey: .dirty)
        try container.encode(merged, forKey: .merged)
        try container.encode(verdict, forKey: .verdict)
        try container.encode(reason, forKey: .reason)
        try container.encode(idleDays, forKey: .idleDays)
        try container.encode(locked, forKey: .locked)
        try container.encode(prunable, forKey: .prunable)
        try container.encode(isMain, forKey: .isMain)
        try container.encode(headCommitDate, forKey: .headCommitDate)
        try container.encode(access, forKey: .access)
    }
}

struct WorktreeScan: Codable, Sendable {
    var worktrees: [WorktreeInfo]
    var totalBytes: Int64
    var reclaimableBytes: Int64

    var safeCount: Int { worktrees.filter { $0.verdict == .safe }.count }
    var reviewCount: Int { worktrees.filter { $0.verdict == .review }.count }
}

// MARK: - Quick clean

enum QuickCleanKind: String, Codable, Sendable {
    case cache
    case worktree
    case docker
}

struct QuickCleanItem: Codable, Sendable, Identifiable, Equatable {
    var id: String
    var kind: QuickCleanKind
    var name: String
    var path: String?
    /// Every path that will be trashed (cache entries can span several directories).
    var paths: [String]
    var bytes: Int64
    var detail: String
    /// The maintainer command that will be run, when one is used.
    var command: [String]?
    var requiresDaemon: Bool
    /// Parent repository, for worktree items.
    var repo: String?

    var willUseTrash: Bool { command == nil && kind != .docker }

    init(
        id: String,
        kind: QuickCleanKind,
        name: String,
        path: String?,
        paths: [String] = [],
        bytes: Int64,
        detail: String,
        command: [String]? = nil,
        requiresDaemon: Bool = false,
        repo: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.path = path
        self.paths = paths.isEmpty ? [path].compactMap({ $0 }) : paths
        self.bytes = bytes
        self.detail = detail
        self.command = command
        self.requiresDaemon = requiresDaemon
        self.repo = repo
    }
}

struct QuickCleanReport: Codable, Sendable {
    var items: [QuickCleanItem]
    var totalBytes: Int64
    var localSnapshotCount: Int
    var localSnapshots: [String]
    var dockerAvailable: Bool
}

// MARK: - Full report

struct ScanMeta: Codable, Sendable {
    var generatedAt: Date
    var fake: Bool
    var version: String
    var durationMS: Int
    var machine: String
}

struct ScanReport: Codable, Sendable {
    var disk: DiskStats
    var caches: [CacheEntry]
    var worktrees: [WorktreeInfo]
    var quickClean: QuickCleanReport
    var meta: ScanMeta
}

// MARK: - Explorer

struct ExplorerNode: Codable, Sendable, Identifiable, Equatable {
    var path: String
    var name: String
    var bytes: Int64
    var isDirectory: Bool
    var isSymbolicLink: Bool
    var childCount: Int?
    var modified: Date?
    /// Why the row has no size: `no access` (refused) or `off — enable` (not opted in).
    var access: AccessState = .ok

    var id: String { path }
}

// MARK: - History

struct HistoryRemoval: Codable, Sendable, Equatable {
    var id: String
    var name: String
    var path: String?
    var bytes: Int64
    var method: String
    var ok: Bool
    var error: String?

    /// Declared explicitly so the synthesized encoder keeps writing exactly the keys it
    /// always wrote — only decoding is relaxed (see `init(from:)` below).
    enum CodingKeys: String, CodingKey {
        case id, name, path, bytes, method, ok, error
    }
}

struct HistoryRun: Codable, Sendable, Equatable {
    var timestamp: Date
    var items: [HistoryRemoval]
    var bytesClaimed: Int64
    var bytesMeasured: Int64?
    var freeBefore: Int64?
    var freeAfter: Int64?

    var itemCount: Int { items.count }

    /// Declared explicitly (and `CaseIterable`) so the tolerant reader can tell a run from
    /// an unrelated JSON object, while the synthesized encoder keeps writing exactly the
    /// keys it always wrote.
    enum CodingKeys: String, CodingKey, CaseIterable {
        case timestamp, items, bytesClaimed, bytesMeasured, freeBefore, freeAfter
    }
}

// MARK: - Trend samples

/// How often the app records a storage sample (Settings → Trend sampling).
///
/// `rawValue` is what lands in the persisted settings JSON, so it stays short and stable.
enum SampleInterval: String, Codable, Sendable, CaseIterable, Comparable {
    case off
    case sixHours = "6h"
    case twelveHours = "12h"
    case twentyFourHours = "24h"

    /// The default: twice a day.
    static let `default`: SampleInterval = .twelveHours

    /// Seconds between samples, or nil when sampling is switched off.
    var seconds: TimeInterval? {
        switch self {
        case .off: nil
        case .sixHours: 6 * 3_600
        case .twelveHours: 12 * 3_600
        case .twentyFourHours: 24 * 3_600
        }
    }

    /// The label the ledger prints: small, monospaced, no spaces to break the column.
    var label: String {
        switch self {
        case .off: "off"
        case .sixHours: "6h"
        case .twelveHours: "12h"
        case .twentyFourHours: "24h"
        }
    }

    /// Ordered shortest-to-longest, so the Settings picker reads 6h / 12h / 24h / off.
    static let ordered: [SampleInterval] = [.sixHours, .twelveHours, .twentyFourHours, .off]

    /// Ordering follows the interval length, with `off` last ("never" is the longest wait).
    static func < (lhs: SampleInterval, rhs: SampleInterval) -> Bool {
        switch (lhs.seconds, rhs.seconds) {
        case let (a?, b?): a < b
        case (nil, nil): false
        case (nil, _): false
        case (_, nil): true
        }
    }
}

// MARK: - Menu bar

/// What the menu-bar item shows (Settings → Menu bar).
///
/// `rawValue` is what lands in the persisted settings JSON, so it stays short and stable.
enum MenuBarStyle: String, Codable, Sendable, CaseIterable {
    /// The single-line figure: `41 GB` in the menu bar's own text size and ink, vermilion only
    /// under alert. The default.
    case compact
    /// The two-line stack: the free-space figure in whole gigabytes over `GB free`, the unit
    /// tinted by pressure.
    case stack
    /// The fill bar plus the free-space figure — the classic RAM-monitor title.
    case bar
    /// The compact disk gauge: fill = used capacity, colour = pressure.
    case disk
    /// The free-space figure as monospaced text — what the app shipped with.
    case text
    /// Used capacity as `91%`, in the gauge's tier colours.
    case percent

    /// Only users with no stored preference land here: a persisted choice always wins, and a
    /// settings blob from before the gauge existed has no key at all (see `AppSettings`).
    static let `default`: MenuBarStyle = .compact

    /// The label the segmented control prints.
    var label: String {
        switch self {
        case .compact: "Compact"
        case .stack: "Stack"
        case .bar: "Bar"
        case .disk: "Disk"
        case .text: "Text"
        case .percent: "Percent"
        }
    }

    /// Compact first (it is the default), then the stack, then the bar, then the cylinder, then
    /// the two text styles.
    static let ordered: [MenuBarStyle] = [.compact, .stack, .bar, .disk, .text, .percent]

    /// What the ring-gauge builds wrote for this slot. The cylinder replaced the ring in the
    /// same place, so the old name decodes to `.disk` instead of falling back to the default
    /// (which would be the same answer today, but not if the default ever moves).
    static let legacyRawValue = "ring"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if let style = MenuBarStyle(rawValue: raw) {
            self = style
        } else if raw == Self.legacyRawValue {
            self = .disk
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "unknown menu-bar style: \(raw)"
            )
        }
    }
}

/// Why a sample was taken. Not stored — it only explains a sample to the caller and the CLI.
enum SampleTrigger: String, Sendable, CaseIterable {
    case launch
    case timer
    case reclaim
    case cli
}

/// One row of `samples.jsonl`: free space plus the size of every tracked item.
///
/// The on-disk shape is exactly `{"t": epochSeconds, "free": bytes, "items": {...}}` —
/// `t` is a number, not the ISO-8601 string the history log uses, because a sample is
/// read as a series and the compact stamp keeps each line short.
struct SampleRecord: Sendable, Equatable {
    var t: Date
    var free: Int64
    /// Cache entry id or linked worktree path → bytes at `t`.
    var items: [String: Int64]

    /// Whole seconds only: the JSONL stamp is rounded on write, so the value a caller holds
    /// and the one read back from the file are always identical.
    init(t: Date, free: Int64, items: [String: Int64] = [:]) {
        self.t = Date(timeIntervalSince1970: t.timeIntervalSince1970.rounded())
        self.free = free
        self.items = items
    }

    var epoch: Double { t.timeIntervalSince1970 }

    /// Size recorded for one tracked item, when the sample carries it.
    func bytes(of key: String) -> Int64? { items[key] }
}

extension SampleRecord: Codable {
    enum CodingKeys: String, CodingKey {
        case t, free, items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A sample without a stamp cannot be placed on a time axis, so it is junk:
        // `t` is required (as epoch seconds, or an ISO-8601 string) and throws otherwise.
        if let seconds = c.lenient(Double.self, .t) {
            t = Date(timeIntervalSince1970: seconds)
        } else if let iso = c.lenient(String.self, .t), let date = Date.iso8601(iso) {
            t = date
        } else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "sample carries no usable `t`")
            )
        }
        guard let free = c.lenient(Int64.self, .free) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "sample carries no `free` byte count")
            )
        }
        self.free = free
        // A missing or malformed item map still yields a usable free-space sample.
        items = c.lenient([String: Int64].self, .items) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Whole seconds: the sampler stamps `Date()`, and a fractional epoch only adds noise.
        try container.encode(t.timeIntervalSince1970.rounded(), forKey: .t)
        try container.encode(free, forKey: .free)
        try container.encode(items, forKey: .items)
    }
}

extension Date {
    /// ISO-8601 with fractional seconds, falling back to the whole-second form.
    static func iso8601(_ text: String) -> Date? {
        withFormat([.withInternetDateTime], text) ?? withFormat([.withInternetDateTime, .withFractionalSeconds], text)
    }

    private static func withFormat(_ format: ISO8601DateFormatter.Options, _ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = format
        return formatter.date(from: text)
    }
}

// MARK: - Tolerant history decoding
//
// The on-disk format is unchanged — these initializers only relax *reading*, so a log
// written by an older build (or cut off mid-line by a crash) still loads instead of
// hiding every run behind one bad record. They live in an extension so the memberwise
// initializers stay synthesized.

extension HistoryRemoval {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(String.self, .name) ?? ""
        path = c.lenient(String.self, .path)
        bytes = c.lenient(Int64.self, .bytes) ?? 0
        method = c.lenient(String.self, .method) ?? ""
        // A removal that never recorded a failure is a success: `ok` was only added later.
        ok = c.lenient(Bool.self, .ok) ?? true
        error = c.lenient(String.self, .error)
        // Identity falls back to the path, then the name, so sub-rows stay distinct.
        id = c.lenient(String.self, .id) ?? (path ?? name)
    }
}

extension HistoryRun {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A JSON object carrying none of the run keys is not a run — junk in the file, or
        // a record from another log — so it still fails to decode and gets skipped.
        guard HistoryRun.CodingKeys.allCases.contains(where: { c.contains($0) }) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "object carries none of the history-run keys"
                )
            )
        }
        items = c.lenient([HistoryRemoval].self, .items) ?? []
        bytesMeasured = c.lenient(Int64.self, .bytesMeasured)
        freeBefore = c.lenient(Int64.self, .freeBefore)
        freeAfter = c.lenient(Int64.self, .freeAfter)
        // Without a claimed total, the items are the only evidence of what the run
        // intended to free.
        bytesClaimed = c.lenient(Int64.self, .bytesClaimed)
            ?? items.reduce(Int64(0)) { $0 + $1.bytes }
        timestamp = c.lenient(Date.self, .timestamp)
            ?? c.lenient(Double.self, .timestamp).map { Date(timeIntervalSince1970: $0) }
            // Undated: the ledger still lists the run, at the bottom, as `undated`.
            ?? Date.distantPast
    }
}

extension KeyedDecodingContainer {
    /// Value for `key`, or nil when it is absent, null or of an unexpected type.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        try? decodeIfPresent(type, forKey: key)
    }
}

// MARK: - Access state decoding
//
// `access` is newer than the report format, so a dump written by an older build simply
// lacks the key. Its absence means the row was measured normally.

extension CacheEntry {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        path = try c.decode(String.self, forKey: .path)
        paths = try c.decode([String].self, forKey: .paths)
        bytes = try c.decode(Int64.self, forKey: .bytes)
        safety = try c.decode(Safety.self, forKey: .safety)
        lastModified = try c.decodeIfPresent(Date.self, forKey: .lastModified)
        cleanerKind = try c.decode(CleanerKind.self, forKey: .cleanerKind)
        cleanCommand = try c.decodeIfPresent([String].self, forKey: .cleanCommand)
        requiresDaemon = try c.decode(Bool.self, forKey: .requiresDaemon)
        exists = try c.decode(Bool.self, forKey: .exists)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        access = c.lenient(AccessState.self, .access) ?? .ok
    }
}

extension WorktreeInfo {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        repo = try c.decode(String.self, forKey: .repo)
        branch = try c.decode(String.self, forKey: .branch)
        sizeBytes = try c.decode(Int64.self, forKey: .sizeBytes)
        dirty = try c.decode(Bool.self, forKey: .dirty)
        merged = try c.decode(MergedState.self, forKey: .merged)
        verdict = try c.decode(WorktreeVerdict.self, forKey: .verdict)
        reason = try c.decode(String.self, forKey: .reason)
        idleDays = try c.decode(Double.self, forKey: .idleDays)
        locked = try c.decode(Bool.self, forKey: .locked)
        prunable = try c.decode(Bool.self, forKey: .prunable)
        isMain = try c.decode(Bool.self, forKey: .isMain)
        headCommitDate = try c.decodeIfPresent(Date.self, forKey: .headCommitDate)
        access = c.lenient(AccessState.self, .access) ?? .ok
    }
}
