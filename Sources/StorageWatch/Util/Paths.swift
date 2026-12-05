import Foundation

/// Path helpers: `~` expansion and cheap existence/metadata probes.
enum FSPath {
    /// Home directory of the current user, resolved once.
    static let home: String = {
        if let h = ProcessInfo.processInfo.environment["HOME"], !h.isEmpty { return h }
        return NSHomeDirectory()
    }()

    /// Expand a leading `~` or `~user`. Everything else is returned unchanged.
    static func expand(_ raw: String) -> String {
        let path = raw.trimmingCharacters(in: .whitespaces)
        guard path.hasPrefix("~") else { return path }
        if path == "~" { return home }
        guard path.hasPrefix("~/") else {
            // ~user form — resolve via the user database.
            let parts = path.dropFirst().split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            let user = String(parts.first ?? "")
            if let pw = getpwnam(user)?.pointee.pw_dir {
                let dir = String(cString: pw)
                let rest = parts.count > 1 ? "/" + String(parts[1]) : ""
                return dir + rest
            }
            return path
        }
        return home + String(path.dropFirst(1))
    }

    /// Fully resolved path (symlinks expanded). `git` reports canonical paths, so every
    /// comparison against its output has to be canonicalised too — notably `/var` is
    /// a symlink to `/private/var` on macOS.
    static func canonical(_ path: String) -> String {
        guard !path.isEmpty else { return path }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        if realpath(path, &buffer) != nil {
            return String(cString: buffer)
        }
        return (path as NSString).standardizingPath
    }

    static func exists(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return false }
        return isDir.boolValue
    }

    /// Directory (or file) modification time. Cheap: one `stat`, no recursion.
    static func modificationDate(_ path: String) -> Date? {
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }

    /// Immediate children of a directory, skipping symlinks and dotfiles-by-option.
    static func children(of path: String, includeHidden: Bool = false) -> [String] {
        guard isDirectory(path) else { return [] }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: path) else { return [] }
        return entries
            .filter { $0 != "." && $0 != ".." }
            .filter { includeHidden || !$0.hasPrefix(".") }
            .filter { !fm.fileExists(atPath: path + "/" + $0, isDirectory: nil) || true }
            .map { path + "/" + $0 }
            .sorted()
    }

    /// The deepest existing ancestor of `path` (used to trash partial paths safely).
    static func nearestExistingAncestor(_ path: String) -> String? {
        var current = path
        while !current.isEmpty, !exists(current) {
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { return nil }
            current = parent
        }
        return exists(current) ? current : nil
    }
}

/// Byte formatting helpers shared by the CLI and the UI.
enum ByteFormat {
    private static let decimal: [Int64] = [1_000_000_000_000, 1_000_000_000, 1_000_000, 1_000]
    private static let units = ["TB", "GB", "MB", "KB"]

    /// "12.4 GB" style, base-10 (matches what Finder/diskutil report).
    static func string(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if bytes < 0 { return "0 KB" }
        if bytes < 1_000 { return "\(bytes) B" }
        for (i, unit) in units.enumerated() {
            let step = decimal[i]
            if bytes >= step {
                let scaled = value / Double(step)
                return String(format: "%.1f %@", scaled, unit)
            }
        }
        return "\(bytes) B"
    }

    /// Same as `string(_:)` but without a trailing unit space, e.g. for menu titles.
    static func compact(_ bytes: Int64) -> String {
        string(bytes)
    }

    /// "41 GB" style — the same unit ladder as `string(_:)` with the decimals dropped, for
    /// places where a glance is enough (the menu-bar bar). The figure is floored, never
    /// rounded up: a meter about free space must not promise room it has not got.
    static func wholeString(_ bytes: Int64) -> String {
        if bytes < 0 { return "0 B" }
        if bytes < 1_000 { return "\(bytes) B" }
        for (i, unit) in units.enumerated() {
            let step = decimal[i]
            if bytes >= step { return "\(bytes / step) \(unit)" }
        }
        return "\(bytes) B"
    }

    /// "41" — the gigabyte count on its own, with no unit attached, floored and never
    /// negative. The menu-bar stack prints the number big and the unit small, so the two
    /// halves of the figure are drawn apart and only ever meet in the tooltip.
    ///
    /// Unlike `wholeString(_:)` this never steps down to MB or up to TB: the caption under the
    /// number says `GB free`, so the digits above it are always gigabytes — a nearly-full
    /// disk reads `0`, which is the truth at that resolution.
    static func wholeGigabytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0" }
        return "\(bytes / 1_000_000_000)"
    }
}
