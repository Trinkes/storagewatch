import Foundation

/// User-configurable settings, persisted as JSON in UserDefaults.
struct AppSettings: Codable, Sendable, Equatable {
    /// Roots scanned for git repositories / worktrees.
    var scanRoots: [String]
    /// Alert when free space drops below this many bytes.
    var alertThresholdBytes: Int64
    /// A clean, merged worktree must be idle for more than this many days to be SAFE.
    var staleDays: Double
    /// Poll interval for the disk monitor, in seconds.
    var pollIntervalSeconds: Int
    /// When true the app never runs maintainer commands (`uv cache clean`, `brew cleanup`)
    /// and moves cache directories to the Trash instead.
    var preferTrashOverCommands: Bool
    /// Include the per-app breakdown of ~/Library/Caches in scans.
    var includeGenericCacheBreakdown: Bool
    /// Maximum number of generic per-app cache entries to report.
    var genericCacheLimit: Int
    /// How often the trend sampler records a storage sample.
    var sampleInterval: SampleInterval
    /// What the menu-bar item shows: the free-space figure on one line, that figure stacked
    /// over its unit, the fill bar plus the figure, the disk gauge, the free-space text or the
    /// used percent.
    var menuBarStyle: MenuBarStyle
    /// Personal folders the user opted in to scanning (Settings → Protected folders).
    /// Empty by default: Desktop, Documents, Downloads and Music stay untouched until the
    /// user says otherwise, so the app never raises an access prompt on its own.
    var protectedFolders: [ProtectedFolder]

    static let `default` = AppSettings(
        scanRoots: [
            "~/projects",
            "~/src",
            "~/dev",
            "~/work",
            "~/.claude/worktrees",
            "~/.cursor/worktrees",
            "~/.codex/worktrees",
        ],
        alertThresholdBytes: 20 * 1_000 * 1_000 * 1_000,
        staleDays: 7,
        pollIntervalSeconds: 60,
        preferTrashOverCommands: false,
        includeGenericCacheBreakdown: true,
        genericCacheLimit: 30,
        sampleInterval: .default,
        menuBarStyle: .default,
        protectedFolders: []
    )

    /// Expands `~` in every scan root.
    var expandedScanRoots: [String] { scanRoots.map { FSPath.expand($0) } }

    /// The scan policy the protected-folder toggles add up to.
    var folderPolicy: ProtectedFolderPolicy { ProtectedFolderPolicy(enabled: Set(protectedFolders)) }

    /// Opt-in state for one folder, for the Settings checkbox.
    func isAllowed(_ folder: ProtectedFolder) -> Bool { protectedFolders.contains(folder) }

    /// Sets one opt-in, keeping the stored list in `ProtectedFolder.allCases` order so the
    /// persisted JSON is stable.
    mutating func setAllowed(_ folder: ProtectedFolder, _ enabled: Bool) {
        var on = Set(protectedFolders)
        if enabled { on.insert(folder) } else { on.remove(folder) }
        protectedFolders = ProtectedFolder.allCases.filter { on.contains($0) }
    }
}

extension AppSettings {
    /// Tolerant decode: a settings blob written by an older build simply lacks the newer
    /// keys, and each one falls back to its default instead of discarding the whole file.
    /// (The synthesized decoder would throw, and `SettingsStore.load()` would silently keep
    /// every default — losing the user's thresholds and scan roots.)
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings.default
        scanRoots = c.lenient([String].self, .scanRoots) ?? defaults.scanRoots
        alertThresholdBytes = c.lenient(Int64.self, .alertThresholdBytes) ?? defaults.alertThresholdBytes
        staleDays = c.lenient(Double.self, .staleDays) ?? defaults.staleDays
        pollIntervalSeconds = c.lenient(Int.self, .pollIntervalSeconds) ?? defaults.pollIntervalSeconds
        preferTrashOverCommands = c.lenient(Bool.self, .preferTrashOverCommands) ?? defaults.preferTrashOverCommands
        includeGenericCacheBreakdown = c.lenient(Bool.self, .includeGenericCacheBreakdown) ?? defaults.includeGenericCacheBreakdown
        genericCacheLimit = c.lenient(Int.self, .genericCacheLimit) ?? defaults.genericCacheLimit
        sampleInterval = c.lenient(SampleInterval.self, .sampleInterval) ?? defaults.sampleInterval
        // A blob written before the gauge existed has no style: the compact line is the
        // default, and it is only ever handed to people who never chose one — a stored value
        // wins.
        menuBarStyle = c.lenient(MenuBarStyle.self, .menuBarStyle) ?? defaults.menuBarStyle
        // Settings written before the opt-ins existed simply have none: everything personal
        // stays off, which is the safe reading.
        let stored = c.lenient([ProtectedFolder].self, .protectedFolders) ?? []
        protectedFolders = ProtectedFolder.allCases.filter { stored.contains($0) }
    }
}

/// Persistence for `AppSettings`. Backed by UserDefaults for the GUI; tests inject a
/// scratch `UserDefaults` suite or use `AppSettingsStore(inMemory:)`.
@MainActor
final class SettingsStore {
    private static let key = "pt.trinkes.storagewatch.settings"

    private let defaults: UserDefaults
    private(set) var settings: AppSettings

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = AppSettings.default
        load()
    }

    static func inMemory() -> SettingsStore {
        SettingsStore(defaults: UserDefaults(suiteName: "pt.trinkes.storagewatch.tests.\(UUID().uuidString)") ?? .standard)
    }

    func load() {
        guard let raw = defaults.string(forKey: Self.key), let data = raw.data(using: .utf8) else { return }
        if let decoded = try? JSONDecoder.settingsDecoding.decode(AppSettings.self, from: data) {
            settings = decoded
        }
    }

    func update(_ mutate: (inout AppSettings) -> Void) {
        mutate(&settings)
        if let data = try? JSONEncoder.settingsEncoding.encode(settings), let raw = String(data: data, encoding: .utf8) {
            defaults.set(raw, forKey: Self.key)
        }
    }
}

extension JSONDecoder {
    /// Shared decoder: ISO8601 dates, which is what the encoder writes.
    static var settingsDecoding: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

extension JSONEncoder {
    static var settingsEncoding: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
