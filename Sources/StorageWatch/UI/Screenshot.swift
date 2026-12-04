import AppKit
import SwiftUI

/// Offscreen renderer behind `--screenshot`: the sanctioned visual-verification path.
///
/// The themed window content is hosted in an offscreen `NSWindow`, laid out, and
/// cached to PNG for both appearances — no user interaction, no frontmost app, and no
/// screen-recording permission. Fake mode (`STORAGEWATCH_FAKE=1`) is honoured, so the
/// images are reproducible without touching the real disk.
@MainActor
enum ScreenshotRenderer {
    /// Matches the main window's default content size.
    static let contentSize = NSSize(width: 1_020, height: 680)

    private enum Variant: String, CaseIterable {
        case light, dark

        var appearance: NSAppearance? {
            NSAppearance(named: self == .light ? .aqua : .darkAqua)
        }

        var colorScheme: ColorScheme {
            self == .light ? .light : .dark
        }
    }

    /// Renders `tab` to `<path stem>-light.png` and `<path stem>-dark.png`.
    /// Returns the files written; empty means nothing could be rendered.
    static func capture(tab: ContentView.Tab, to path: String) async -> [String] {
        let (history, samples) = await captureStores()
        let model = AppModel(historyStore: history, sampleStore: samples, onboarding: captureOnboarding)
        await model.refreshAll()
        await model.explorerOpen(model.explorerPath)
        return await render(model: model, screen: tab.rawValue, to: path) { variant in
            host(ContentView(initialTab: tab), in: model, variant: variant)
        }
    }

    /// The `--screenshot reclaim` screen: the Clean tab taken over by the live Reclaim
    /// Progress panel, frozen mid-run (three entries done, one running, the rest queued).
    /// Fake mode (`STORAGEWATCH_FAKE=1`) makes the dataset and the streamed output
    /// deterministic; nothing is deleted either way, because no run is started.
    static func captureReclaim(to path: String) async -> [String] {
        let (history, samples) = await captureStores()
        let model = AppModel(historyStore: history, sampleStore: samples, onboarding: captureOnboarding)
        await model.refreshAll()
        await model.explorerOpen(model.explorerPath)
        model.reclaim.seedDemoRun(items: model.quickClean.items)
        return await render(model: model, screen: "Reclaim", to: path) { variant in
            host(ContentView(initialTab: .clean), in: model, variant: variant)
        }
    }

    /// The `--screenshot history` screen: the History tab with the seeded trend and one
    /// run expanded.
    ///
    /// Fake mode seeds four plausible runs and a 60-day sample series into scratch files
    /// (see `captureStores`), so the frame is reproducible and the real
    /// `~/Library/Application Support/StorageWatch/history.json` and `samples.jsonl` are
    /// never written to. In real mode the user's own logs are listed; the tab only ever
    /// reads them.
    static func captureHistory(to path: String) async -> [String] {
        let (store, sampleStore) = await captureStores()
        let model = AppModel(historyStore: store, sampleStore: sampleStore, onboarding: captureOnboarding)
        await model.refreshAll()
        await model.explorerOpen(model.explorerPath)
        // Expand the run that has a failure, so the sub-rows and the vermilion reason are
        // in the frame; with no failures, expand the newest run.
        let rows = HistoryLedger.rows(of: model.history)
        if let row = rows.first(where: \.hasFailures) ?? rows.first {
            model.historyExpanded = [row.id]
        }
        return await render(model: model, screen: "History", to: path) { variant in
            host(ContentView(initialTab: .history), in: model, variant: variant)
        }
    }

    /// Fake mode always shows the first-launch line, so the published Clean frame carries
    /// it; the real app shows it once ever.
    private static var captureOnboarding: OnboardingStore {
        AppEnvironment.isFake ? OnboardingStore.temporary() : OnboardingStore()
    }

    /// The logs a capture reads. In fake mode they are scratch files seeded with the
    /// published dataset, so a frame is reproducible and none of the user's own history,
    /// totals or trend ever ends up in a screenshot.
    private static func captureStores() async -> (HistoryStore, SampleStore) {
        guard AppEnvironment.isFake else { return (HistoryStore(), SampleStore()) }
        let history = HistoryStore.temporary()
        _ = await history.write(Fake.history())
        let samples = SampleStore.temporary()
        _ = await samples.write(Fake.samples())
        return (history, samples)
    }

    /// Shared offscreen window machinery: one window per appearance, laid out and cached
    /// to PNG.
    private static func render(
        model: AppModel,
        screen: String,
        to path: String,
        root: @MainActor (Variant) -> AnyView
    ) async -> [String] {
        // A window server connection is required to lay out and cache the view tree.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        var written: [String] = []
        for variant in Variant.allCases {
            guard let appearance = variant.appearance else { continue }
            let url = destination(for: path, variant: variant)

            let hosting = NSHostingView(rootView: root(variant))
            hosting.frame = NSRect(origin: .zero, size: contentSize)

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: contentSize),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.appearance = appearance
            window.backgroundColor = Ledger.paperNS
            window.title = "StorageWatch — \(screen)"
            window.contentView = hosting
            defer { window.orderOut(nil) }
            window.orderFront(nil)
            window.displayIfNeeded()
            hosting.layoutSubtreeIfNeeded()

            // Let the view's own `.task` work settle before capturing.
            try? await Task.sleep(for: .milliseconds(600))
            await waitUntilIdle(model)
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { continue }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]),
                  (try? data.write(to: url)) != nil
            else { continue }
            written.append(url.path)
        }
        return written
    }

    /// Wraps a screen for offscreen capture: model in the environment, one forced
    /// appearance, and the key control state so prominent controls render tinted rather
    /// than in the inactive grey used for background windows.
    private static func host<V: View>(_ view: V, in model: AppModel, variant: Variant) -> AnyView {
        AnyView(
            view
                .environment(model)
                .environment(\.colorScheme, variant.colorScheme)
                .environment(\.controlActiveState, .key)
        )
    }

    /// `<dir>/<stem>-<variant>.png`
    private static func destination(for path: String, variant: Variant) -> URL {
        let url = URL(fileURLWithPath: path)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        return url.deletingLastPathComponent().appendingPathComponent("\(stem)-\(variant.rawValue).\(ext)")
    }

    /// Waits for every scan/measure task the model is running to finish.
    private static func waitUntilIdle(_ model: AppModel, timeout: TimeInterval = 300) async {
        let deadline = Date().addingTimeInterval(timeout)
        while model.isBusy, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
