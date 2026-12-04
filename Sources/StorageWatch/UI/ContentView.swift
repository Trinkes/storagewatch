import SwiftUI

/// Root of the main window.
///
/// Navigation stays native (a standard `TabView`); the Terminal Ledger theme is
/// applied through the page background, fonts and the single accent colour.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Tab = .clean

    enum Tab: String, CaseIterable, Identifiable {
        case clean = "Clean"
        case caches = "Caches"
        case worktrees = "Worktrees"
        case explorer = "Explorer"
        case history = "History"
        case settings = "Settings"

        var id: String { rawValue }

        /// Printed heading for the tab strip — small-caps, letterspaced.
        var ledgerTitle: String {
            rawValue.uppercased()
        }
    }

    /// `initialTab` lets `--screenshot` open the window on a given tab; the app itself
    /// always starts on Clean.
    init(initialTab: Tab = .clean) {
        _selection = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selection) {
            CleanTab()
                .tabItem { Text(Tab.clean.ledgerTitle) }
                .tag(Tab.clean)

            CachesTab()
                .tabItem { Text(Tab.caches.ledgerTitle) }
                .tag(Tab.caches)

            WorktreesTab()
                .tabItem { Text(Tab.worktrees.ledgerTitle) }
                .tag(Tab.worktrees)

            ExplorerTab()
                .tabItem { Text(Tab.explorer.ledgerTitle) }
                .tag(Tab.explorer)

            HistoryTab()
                .tabItem { Text(Tab.history.ledgerTitle) }
                .tag(Tab.history)

            SettingsTab()
                .tabItem { Text(Tab.settings.ledgerTitle) }
                .tag(Tab.settings)
        }
        .ledgerPage()
        .frame(minWidth: 880, minHeight: 560)
        .safeAreaInset(edge: .bottom) { StatusBar() }
        .onReceive(NotificationCenter.default.publisher(for: .storageWatchSelectCleanTab)) { _ in
            selection = .clean
        }
        .task {
            if model.caches.isEmpty && model.worktreeScan.worktrees.isEmpty {
                await model.refreshAll()
            }
            await model.explorerOpen(model.explorerPath)
        }
    }
}

/// Bottom strip shared by every tab: a footer rule over monospace figures.
private struct StatusBar: View {
    @Environment(AppModel.self) private var model

    private var measuring: Bool { model.isBusy }

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 12) {
                if measuring {
                    Text("···")
                        .font(Ledger.mono(.callout))
                        .foregroundStyle(Ledger.inkTertiary)
                }
                Text(model.statusMessage ?? (model.lastScanAt.map { "Last scan \(Ledger.timeStamp($0))" } ?? "Not scanned yet"))
                    .font(Ledger.mono(.callout))
                    .foregroundStyle(Ledger.inkSecondary)
                    .lineLimit(1)
                Spacer()
                if AppEnvironment.isFake {
                    Text("FAKE MODE")
                        .font(Ledger.caption())
                        .tracking(1.4)
                        .foregroundStyle(Ledger.inkSecondary)
                }
                Text("\(ByteFormat.string(model.disk.freeBytes)) free")
                    .font(Ledger.mono(.callout))
                    .foregroundStyle(model.isLowSpace ? Ledger.accent : Ledger.inkSecondary)
                    .accessibilityLabel(model.isLowSpace ? "Low space: \(ByteFormat.string(model.disk.freeBytes)) free" : "\(ByteFormat.string(model.disk.freeBytes)) free")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Ledger.paper)
        }
    }
}
