import AppKit
import SwiftUI

/// Full catalog with measured sizes, printed as ledger rows grouped into sections.
/// `safe` entries are pre-selected on the Clean tab; `review` entries can be cleaned
/// one at a time.
struct CachesTab: View {
    @Environment(AppModel.self) private var model
    @State private var filter: Filter = .all
    @State private var pending: CacheEntry?
    @State private var query = ""

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case safe = "Safe"
        case review = "Review"
        var id: String { rawValue }
    }

    /// Ledger sections, in print order. Presentation only — the catalog itself is
    /// untouched.
    private enum Section: String, CaseIterable {
        /// Rows macOS refused. Printed first: they are the only ones the user can act on,
        /// and a size-sorted ledger would bury them at the bottom of their group.
        case needsAccess = "Needs access"
        case packages = "Packages"
        case xcode = "Xcode"
        case browsers = "Browsers"
        case apps = "Apps"
        case system = "System"

        /// Catalog ids belonging to the section; anything else (the per-app breakdown)
        /// falls through to `apps`.
        static func section(for entry: CacheEntry) -> Section {
            switch entry.id {
            case "uv", "pip", "poetry", "npm", "pnpm", "homebrew", "go-build", "cargo":
                .packages
            case "derived-data", "simulator-caches", "ios-device-support":
                .xcode
            case "chrome-cache", "safari-cache", "playwright", "cypress", "puppeteer", "huggingface", "vscode-vsix":
                .browsers
            case "docker-dangling", "trash":
                .system
            default:
                .apps
            }
        }
    }

    private var entries: [CacheEntry] {
        model.caches.filter { entry in
            (filter == .all || (filter == .safe && entry.safety == .safe) || (filter == .review && entry.safety == .review))
            && (query.isEmpty
                || entry.name.localizedCaseInsensitiveContains(query)
                || entry.path.localizedCaseInsensitiveContains(query))
        }
    }

    private var sections: [(section: Section, items: [CacheEntry])] {
        let refused = entries.filter { $0.access == .denied }
        var grouped: [(section: Section, items: [CacheEntry])] = []
        if !refused.isEmpty { grouped.append((.needsAccess, refused)) }
        grouped += Section.allCases.filter { $0 != .needsAccess }.compactMap { section in
            let items = entries.filter { Section.section(for: $0) == section && $0.access != .denied }
            return items.isEmpty ? nil : (section, items)
        }
        return grouped
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Hairline()

            if model.isScanningCaches && model.caches.isEmpty {
                LedgerMeasuring(text: "measuring caches")
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if sections.isEmpty {
                LedgerEmpty(
                    text: "no cache entries match",
                    detail: "Clear the filter, or press Rescan to measure the catalog again."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sections, id: \.section) { group in
                            SectionRule(
                                group.section.rawValue,
                                trailing: group.section == .needsAccess
                                    ? "\(group.items.count) · grant to measure"
                                    : "\(group.items.count)"
                            )
                            ForEach(group.items) { entry in
                                row(entry)
                            }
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
            pending.map { "Clean \($0.name)?" } ?? "Clean?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { entry in
            Button("Move to Trash / run cleaner") {
                Task { await model.cleanCache(entry) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("\(entry.path)\n\(ByteFormat.string(entry.bytes))\n\n\(entry.note ?? "")")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("CACHES")
                .font(Ledger.caption(11))
                .tracking(2)
                .foregroundStyle(Ledger.inkSecondary)
            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            TextField("filter by name or path", text: $query)
                .textFieldStyle(.roundedBorder)
                .font(Ledger.mono(.callout))
                .frame(maxWidth: 260)
            Spacer()
            Button(model.isScanningCaches ? "···" : "Rescan") {
                Task { await model.rescanCaches() }
            }
            .disabled(model.isScanningCaches)
            .help("Measure the catalog again. Clears this session's refusals, so a folder you just granted is picked up.")
        }
        .padding(16)
    }

    @ViewBuilder
    private func row(_ entry: CacheEntry) -> some View {
        LedgerRow(secondary: entry.path.isEmpty ? "—" : entry.path, note: markers(for: entry)) {
            LedgerLine(
                name: entry.name,
                badge: entry.access.label ?? entry.safety.label,
                badgeColor: badgeColor(for: entry),
                size: entry.access == .ok && entry.exists ? Ledger.size(entry.bytes) : Ledger.blank,
                sizeColor: entry.access == .ok ? Ledger.ink : Ledger.inkSecondary,
                age: Ledger.age(entry.lastModified)
            ) {
                actions(for: entry)
            }
        }
    }

    /// The access state is printed in secondary ink; only the `review` tier is vermilion.
    private func badgeColor(for entry: CacheEntry) -> Color {
        if entry.access != .ok { return Ledger.inkSecondary }
        return entry.safety == .safe ? Ledger.inkSecondary : Ledger.accent
    }

    /// Secondary signals stay monochrome: opacity and wording, never a second hue.
    /// A row that could not be measured says so first, with the pane that can fix it.
    private func markers(for entry: CacheEntry) -> String? {
        var parts: [String] = []
        if let hint = entry.access.hint(for: entry.path) { parts.append(hint) }
        if entry.requiresDaemon { parts.append("needs Docker daemon") }
        if !entry.exists && entry.access == .ok { parts.append("not present") }
        if let note = entry.note { parts.append(note) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func actions(for entry: CacheEntry) -> some View {
        HStack(spacing: 6) {
            // Nothing is offered for a row that was never measured: no Clean without a
            // size, and no delete on a folder the app could not even read.
            switch entry.access {
            case .denied:
                GrantAccessButton(path: entry.path)
            case .off:
                if let folder = ProtectedFolder.containing(entry.path) {
                    EnableFolderButton(folder: folder)
                }
            case .ok:
                if entry.cleanerKind == .trashFolder {
                    Button("Open Trash") { Trash.openInFinder() }
                        .controlSize(.small)
                } else if entry.isDocker {
                    Button("Prune dangling") { pending = entry }
                        .controlSize(.small)
                        .ledgerAccent()
                        .disabled(entry.cleanCommand == nil)
                } else if entry.exists && entry.bytes > 0 {
                    Button("Clean") { pending = entry }
                        .controlSize(.small)
                        .ledgerAccent()
                } else {
                    Button("Reveal") { reveal(entry.path) }
                        .controlSize(.small)
                        .disabled(!FSPath.exists(entry.path))
                }
            }
        }
    }

    private func reveal(_ path: String) {
        guard !path.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
