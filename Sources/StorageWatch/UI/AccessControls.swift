import AppKit
import SwiftUI

// MARK: - Access controls
//
// The two affordances the graceful-degradation states come with: `Grant…` on a row macOS
// refused to read, which opens exactly the System Settings pane that can change the
// answer, and `Enable` on a row the user has not opted in to yet.

/// Opens the System Settings pane that can grant access to `path` — Files and Folders for
/// a personal folder, Full Disk Access for a domain only FDA can reach.
@MainActor
func grantAccess(to path: String) {
    guard let url = URL(string: TCCPreferences.pane(for: path)) else { return }
    NSWorkspace.shared.open(url)
}

/// `Grant…` — replaces the clean action on a `no access` row.
struct GrantAccessButton: View {
    let path: String

    var body: some View {
        Button("Grant…") { grantAccess(to: path) }
            .controlSize(.small)
            .help(AccessState.denied.hint(for: path) ?? AccessState.grantHint)
            .accessibilityLabel("Grant access to \(path) in System Settings")
    }
}

/// `Enable` — the opt-in, offered where the user is looking at the folder.
struct EnableFolderButton: View {
    @Environment(AppModel.self) private var model
    let folder: ProtectedFolder

    var body: some View {
        Button("Enable") { model.setProtectedFolder(folder, enabled: true) }
            .controlSize(.small)
            .help("Scan \(folder.title) — enable in Settings → Protected folders")
            .accessibilityLabel("Enable scanning \(folder.title)")
    }
}
