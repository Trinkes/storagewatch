import Foundation

// MARK: - Row access state
//
// A row that could not be measured says *why* instead of printing `0 B`: `no access`
// when macOS refused the read (a denied TCC prompt), `off — enable` when the user has
// not opted the folder in yet. Both are printed in secondary ink with a sub-line naming
// the pane that can change the answer.

enum AccessState: String, Codable, Sendable, Equatable {
    /// Measured normally.
    case ok
    /// The OS refused the read (TCC denial, or plain EACCES/EPERM).
    case denied
    /// A protected personal folder the user has not opted in to — never even read.
    case off

    /// The sub-line wording the spec fixes for a refused row.
    static let grantHint = "grant in System Settings → Privacy & Security → Files and Folders"
    /// Same wording, for the domains only Full Disk Access can reach.
    static let fullDiskHint = "grant in System Settings → Privacy & Security → Full Disk Access"
    /// The sub-line for a folder that is switched off in Settings.
    static let offHint = "off — enable in Settings → Protected folders"

    /// The ledger stamp shown in place of the safety/branch badge. `nil` when measured.
    var label: String? {
        switch self {
        case .ok: nil
        case .denied: "no access"
        case .off: "off — enable"
        }
    }

    /// The tooltip-style sub-line for the state, routed to the pane that can change it.
    func hint(for path: String, home: String = FSPath.home) -> String? {
        switch self {
        case .ok: nil
        case .denied: TCCPreferences.requiresFullDiskAccess(path, home: home) ? Self.fullDiskHint : Self.grantHint
        case .off: Self.offHint
        }
    }
}

// MARK: - Protected personal folders

/// The personal folders macOS guards with a per-app access prompt.
///
/// They are opt-in: until the user turns one on, no scanner touches the subtree at all —
/// no `du`, no `stat` walk, and therefore no prompt.
enum ProtectedFolder: String, Codable, Sendable, CaseIterable {
    case desktop
    case documents
    case downloads
    case music

    /// Display name, matching what Finder calls the folder.
    var title: String {
        switch self {
        case .desktop: "Desktop"
        case .documents: "Documents"
        case .downloads: "Downloads"
        case .music: "Music"
        }
    }

    /// The folder's name inside the home directory.
    var relativePath: String { title }

    func path(home: String) -> String {
        (home as NSString).appendingPathComponent(relativePath)
    }

    /// The folder whose subtree contains `path`, whatever its opt-in state — used to put
    /// an `Enable` control on a row that is switched off.
    static func containing(_ path: String, home: String = FSPath.home) -> ProtectedFolder? {
        guard !path.isEmpty else { return nil }
        return allCases.first { folder in
            let root = folder.path(home: home)
            return path == root || path.hasPrefix(root + "/")
        }
    }
}

/// Which protected folders may be scanned, and how to treat the ones that may not.
///
/// A value type so every scanner can carry the user's current opt-ins without reaching
/// for the settings store.
struct ProtectedFolderPolicy: Sendable, Equatable {
    /// Folders the user switched on. Default: none — everything personal stays unread.
    var enabled: Set<ProtectedFolder> = []
    /// Home the folder paths are resolved against (a scratch home in tests).
    var home: String = FSPath.home

    init(enabled: Set<ProtectedFolder> = [], home: String = FSPath.home) {
        self.enabled = enabled
        self.home = home
    }

    /// The disabled folder that covers `path` — the folder itself or any ancestor of it.
    /// `nil` when the path may be read.
    func blockedFolder(for path: String) -> ProtectedFolder? {
        guard !path.isEmpty else { return nil }
        for folder in ProtectedFolder.allCases where !enabled.contains(folder) {
            if prefixes(for: folder).contains(where: { Self.isWithin(path, container: $0) }) {
                return folder
            }
        }
        return nil
    }

    /// True when `path` may be measured at all.
    func allows(_ path: String) -> Bool { blockedFolder(for: path) == nil }

    /// True when `path` *is* a disabled protected folder (the row shows `off — enable`
    /// rather than hiding the folder away).
    func isDisabledRoot(_ path: String) -> Bool {
        guard let folder = blockedFolder(for: path) else { return false }
        return prefixes(for: folder).contains(path)
    }

    /// The folder `path` belongs to, for the `off — enable` row's Enable button.
    func disabledRootFolder(for path: String) -> ProtectedFolder? {
        isDisabledRoot(path) ? blockedFolder(for: path) : nil
    }

    /// Every prefix that names the folder: the home path, and the same folder reached
    /// through the data-volume root, because the Explorer can start there.
    private func prefixes(for folder: ProtectedFolder) -> [String] {
        let direct = folder.path(home: home)
        guard direct.hasPrefix("/Users/") else { return [direct] }
        return [direct, "/System/Volumes/Data" + direct]
    }

    private static func isWithin(_ path: String, container: String) -> Bool {
        path == container || path.hasPrefix(container + "/")
    }
}

// MARK: - Where to grant access

/// The System Settings panes that can grant folder access, and the routing between them.
///
/// Files and Folders only ever lists folders inside the user's home; everything guarded
/// deeper (mail, messages, another app's container, anything outside the home) needs
/// Full Disk Access, so pointing a denial at the wrong pane wastes the user's time.
enum TCCPreferences {
    static let filesFoldersPane = "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesFolders"
    static let fullDiskAccessPane = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    /// Home-relative domains Files and Folders cannot grant.
    static let fullDiskAccessDomains: [String] = [
        // The Trash is not a Files-and-Folders folder: reading it needs Full Disk Access
        // (`du -sk ~/.Trash` answers "Operation not permitted" without it), which is what
        // the Clean header's Trash line and the Trash cache row both have to say.
        ".Trash",
        "Library/Mail",
        "Library/Messages",
        "Library/Safari",
        "Library/Caches/com.apple.Safari",
        "Library/Health",
        "Library/HomeKit",
        "Library/Calendars",
        "Library/IdentityServices",
        "Library/Accounts",
        "Library/Group Containers",
        "Library/Containers",
        "Library/Application Support/MobileSync",
        "Library/Application Support/CallHistoryDB",
        "Library/Application Support/CallHistoryTransactions",
        "Library/Application Support/com.apple.TCC",
    ]

    /// True when only Full Disk Access can grant `path`: one of the domains above, or
    /// anywhere outside the user's own home.
    static func requiresFullDiskAccess(_ path: String, home: String = FSPath.home) -> Bool {
        guard !path.isEmpty else { return false }
        // Anything outside the home directory is not a Files-and-Folders folder.
        guard path.hasPrefix(home + "/") else { return true }
        let relative = String(path.dropFirst(home.count + 1))
        return fullDiskAccessDomains.contains { domain in
            relative == domain || relative.hasPrefix(domain + "/")
        }
    }

    /// The pane that can grant access to `path`.
    static func pane(for path: String, home: String = FSPath.home) -> String {
        requiresFullDiskAccess(path, home: home) ? fullDiskAccessPane : filesFoldersPane
    }
}
