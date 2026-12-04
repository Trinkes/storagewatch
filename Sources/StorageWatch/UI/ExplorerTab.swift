import AppKit
import SwiftUI

/// Lazy drill-down size browser: ledger rows with a 2px proportion rule under the
/// baseline, filled by each entry's share of the parent folder.
struct ExplorerTab: View {
    @Environment(AppModel.self) private var model
    @State private var pendingTrash: ExplorerNode?
    @State private var confirmText = ""

    /// Total of the visible children — the denominator for "share of parent".
    private var parentTotal: Int64 {
        max(1, model.explorerNodes.reduce(Int64(0)) { $0 + $1.bytes })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Hairline()

            if model.explorerLoading {
                LedgerMeasuring(text: "measuring \(model.explorerPath)")
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }

            if model.explorerNodes.isEmpty && !model.explorerLoading {
                LedgerEmpty(
                    text: listingState.label ?? "nothing here",
                    detail: listingState.hint(for: model.explorerPath)
                        ?? "\(model.explorerPath) has no readable children."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.explorerNodes) { node in
                            row(node)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                }
                .ledgerPage()
            }
        }
        .ledgerPage()
        .confirmationDialog(
            pendingTrash.map { "Move \($0.name) to the Trash?" } ?? "",
            isPresented: Binding(get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil; confirmText = "" } }),
            titleVisibility: .visible,
            presenting: pendingTrash
        ) { node in
            Button("Move to Trash", role: .destructive) {
                Task {
                    await model.explorerTrash(node)
                    confirmText = ""
                }
            }
            Button("Cancel", role: .cancel) { confirmText = "" }
        } message: { node in
            Text("\(node.path)\n\(ByteFormat.string(node.bytes)) will be moved to the Trash.")
        }
        .task(id: model.explorerPath) {
            if model.explorerNodes.isEmpty { await model.explorerOpen(model.explorerPath) }
        }
    }

    private var rootBinding: Binding<String> {
        Binding(
            get: { model.explorerPath },
            set: { newValue in Task { await model.explorerOpen(newValue) } }
        )
    }

    /// Why the listing is empty: the folder is switched off, or macOS refused it. Reading
    /// the session's denial memory is cheap — one dictionary lookup, no disk access.
    private var listingState: AccessState {
        ScanGate.preflight(model.explorerPath, folders: model.folderPolicy)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                Task { await model.explorerUp() }
            } label: {
                Text("UP")
                    .font(Ledger.caption(11))
                    .tracking(1.2)
            }
            .disabled(model.explorerPath == "/")
            .help("Go to parent folder")

            breadcrumbs

            Spacer()
            Picker("Root", selection: rootBinding) {
                ForEach(ExplorerService.defaultRoots, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            .font(Ledger.mono(11))
            .fixedSize()

            Button(model.explorerLoading ? "···" : "Refresh") {
                Task { await model.rescanExplorer() }
            }
            .disabled(model.explorerLoading)
            .help("Measure this folder again. Clears this session's refusals.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// The path as one monospace line, " / " between components; each component is
    /// still a real control.
    private var breadcrumbs: some View {
        let crumbs = ExplorerService.breadcrumbs(for: model.explorerPath)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(crumbs, id: \.path) { crumb in
                    Button {
                        Task { await model.explorerOpen(crumb.path) }
                    } label: {
                        Text(crumb.name)
                            .font(Ledger.mono(.callout))
                            .foregroundStyle(crumb.path == model.explorerPath ? Ledger.ink : Ledger.inkSecondary)
                            .underline(crumb.path == model.explorerPath, color: Ledger.ink)
                    }
                    .buttonStyle(.plain)
                    if crumb.path != crumbs.last?.path {
                        Text(crumb.name == "/" ? " " : " / ")
                            .font(Ledger.mono(.callout))
                            .foregroundStyle(Ledger.inkTertiary)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    @ViewBuilder
    private func row(_ node: ExplorerNode) -> some View {
        LedgerRow(
            secondary: nil,
            note: note(for: node),
            proportion: node.access == .ok ? Double(node.bytes) / Double(parentTotal) : nil,
            proportionColor: node.isDirectory ? Ledger.ink : Ledger.inkSecondary
        ) {
            LedgerLine(
                name: displayName(for: node),
                nameColor: node.access == .ok && node.isDirectory ? Ledger.ink : Ledger.inkSecondary,
                badge: node.access.label,
                badgeColor: Ledger.inkSecondary,
                size: node.access == .ok
                    ? (model.explorerLoading ? Ledger.measuring : Ledger.size(node.bytes))
                    : Ledger.blank,
                sizeColor: node.access == .ok && !model.explorerLoading ? Ledger.ink : Ledger.inkTertiary,
                age: Ledger.age(node.modified)
            ) {
                actions(for: node)
            }
        }
        .contextMenu {
            Button("Reveal in Finder") { reveal(node) }
            if node.access == .ok {
                Button("Move to Trash…") { pendingTrash = node }
            }
        }
    }

    /// Directories print with a trailing slash, symlinks with a `→`, the way `ls` does.
    private func displayName(for node: ExplorerNode) -> String {
        if node.isSymbolicLink { return node.name + " →" }
        return node.isDirectory ? node.name + "/" : node.name
    }

    private func note(for node: ExplorerNode) -> String? {
        var parts: [String] = []
        // The state comes first: a row that was never measured should say why before
        // anything else about it.
        if let hint = node.access.hint(for: node.path) { parts.append(hint) }
        if let count = node.childCount, node.isDirectory { parts.append("\(count) items") }
        if node.isSymbolicLink { parts.append("symbolic link") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func actions(for node: ExplorerNode) -> some View {
        HStack(spacing: 6) {
            switch node.access {
            case .denied:
                GrantAccessButton(path: node.path)
            case .off:
                if let folder = ProtectedFolder.containing(node.path) {
                    EnableFolderButton(folder: folder)
                }
            case .ok:
                if node.isDirectory {
                    Button("Open") { Task { await model.explorerOpen(node.path) } }
                        .controlSize(.small)
                } else {
                    Button("Reveal") { reveal(node) }
                        .controlSize(.small)
                }
                Button("Trash") { pendingTrash = node }
                    .controlSize(.small)
                    .ledgerAccent()
            }
        }
        .padding(.leading, 6)
    }

    private func reveal(_ node: ExplorerNode) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.path)])
    }
}
