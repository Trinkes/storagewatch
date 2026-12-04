import Foundation

/// Process-wide environment switches.
enum AppEnvironment {
    /// `STORAGEWATCH_FAKE=1` makes every scanner return an in-memory dataset:
    /// no subprocesses, no disk reads.
    nonisolated(unsafe) private static var fakeOverride: Bool?

    static var isFake: Bool {
        if let fakeOverride { return fakeOverride }
        let raw = (ProcessInfo.processInfo.environment["STORAGEWATCH_FAKE"] ?? "")
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        return ["1", "true", "yes", "on"].contains(raw)
    }

    static func setFake(_ value: Bool?) { fakeOverride = value }

    static var version: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    static var machineName: String { ProcessInfo.processInfo.hostName }

    /// True when running from inside a proper .app bundle (required for UNUserNotificationCenter).
    static var isBundled: Bool {
        let path = Bundle.main.bundlePath
        return path.hasSuffix(".app") && Bundle.main.bundleIdentifier != nil
    }

    static var applicationSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: FSPath.expand("~/Library/Application Support"), isDirectory: true)
        return base.appendingPathComponent("StorageWatch", isDirectory: true)
    }
}
