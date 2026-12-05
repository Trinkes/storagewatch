import AppKit
import SwiftUI

/// Owns the status item and the main window. The SwiftUI view tree is hosted in an
/// `NSHostingView` so the app can stay a plain SwiftPM executable (no .xcodeproj).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = AppModel()
    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private var menu = NSMenu()
    /// The last presentation pushed at the button, so a poll that changed nothing leaves the
    /// item alone. Reassigning `image`/`title` is what makes a status item flicker.
    private var appliedSignature: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Notifier.requestAuthorization()
        buildStatusItem()
        model.onMenuBarChanged = { [weak self] in
            self?.applyMenuBar()
        }
        model.startMonitoring()
        applyMenuBar(force: true)
        Task { @MainActor in
            await self.model.refreshAll()
            // Trigger (1): a sample at launch, when the newest one is older than the
            // configured interval (the sampler owns that gate).
            await self.model.sampleTrend(trigger: .launch)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stopMonitoring()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Status item

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Terminal Ledger: the text styles are monospaced (the compact title brings its own
        // font, which is the same one); the stack, the bar and the disk are drawn images.
        item.button?.font = MenuBarGauge.menuFont
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
    }

    /// Pushes the current disk state and style at the button.
    ///
    /// The compact title is the default: the free-space figure in whole gigabytes with its unit
    /// attached (`41 GB`), drawn as the button's own text at the menu bar's own size and label
    /// colour, so it reads on a light bar, a dark bar or a blue wallpaper; only the alert tier
    /// moves it, and then the whole line goes vermilion. The `Stack` style is the two-line
    /// version of the same figure — the number big over `GB free` small, both in one image so
    /// they cannot drift, with the pressure on the caption. The `Bar` style is a slim 18 × 6 pt
    /// track whose fill is used capacity and whose colour is the tier, next to the same figure
    /// in whole gigabytes; the track and its digits stay neutral. Every style shares the tooltip,
    /// and the styles whose glyph carries no digits also get the figures in the first line of the
    /// menu.
    private func applyMenuBar(force: Bool = false) {
        guard let button = statusItem?.button else { return }
        let signature = model.menuBarSignature
        if !force, signature == appliedSignature { return }
        appliedSignature = signature

        button.toolTip = model.menuBarTooltip
        switch model.settings.menuBarStyle {
        case .compact:
            // One line of the bar's own text, no image: the system places it like any other
            // menu-bar title, so the size and the baseline are never the app's problem.
            button.image = nil
            button.imagePosition = .noImage
            button.attributedTitle = model.menuBarCompactTitle
        case .stack:
            // Both lines are one image: the figure is what the eye lands on, the caption says
            // what it is counting and carries the only hue the style has, at the alert tier.
            // Nothing is drawn beside it, so the image is the whole title.
            button.image = MenuBarGauge.stackImage(
                free: model.disk.freeBytes,
                tier: model.menuBarTier
            )
            button.imagePosition = .imageOnly
            button.title = ""
        case .bar:
            // Glyph plus digits: the bar is the used share, the text is what is left. The
            // digits never take the tier's hue — the fill alone signals pressure.
            button.image = MenuBarGauge.barImage(fraction: model.menuBarFraction, tier: model.menuBarTier)
            button.imagePosition = .imageLeft
            button.attributedTitle = model.menuBarBarTitle
        case .disk:
            button.image = MenuBarGauge.image(fraction: model.menuBarFraction, tier: model.menuBarTier)
            button.imagePosition = .imageOnly
            button.title = ""
        case .text:
            // Exactly the pre-gauge behaviour: plain monospaced free-space text.
            button.image = nil
            button.imagePosition = .noImage
            button.title = model.menuBarTitle
        case .percent:
            button.image = nil
            button.imagePosition = .noImage
            button.attributedTitle = MenuBarGauge.attributedTitle(
                model.menuBarPercent,
                color: model.menuBarTier.arcColor
            )
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // First line: the exact numbers the glyph leaves out.
        let headline = NSMenuItem(
            title: model.menuBarLine,
            action: nil,
            keyEquivalent: ""
        )
        headline.isEnabled = false
        menu.addItem(headline)

        let purgeable = NSMenuItem(
            title: "Purgeable: \(ByteFormat.string(model.disk.purgeableBytes)) · Snapshots: \(model.localSnapshots.count)",
            action: nil,
            keyEquivalent: ""
        )
        purgeable.isEnabled = false
        menu.addItem(purgeable)
        menu.addItem(.separator())

        menu.addItem(actionItem("Open StorageWatch", #selector(showWindow), key: "o"))
        menu.addItem(actionItem("Reclaim Safe Items…", #selector(showCleanTab), key: "r"))
        menu.addItem(actionItem("Refresh Scan", #selector(refreshNow), key: "r", mask: [.command, .shift]))
        menu.addItem(actionItem("Open Trash", #selector(openTrash), key: ""))
        menu.addItem(.separator())

        for worktree in model.worktreeScan.worktrees.filter({ $0.verdict == .safe }).prefix(3) {
            let title = "Remove worktree \((worktree.path as NSString).lastPathComponent) (\(ByteFormat.string(worktree.sizeBytes)))"
            let item = NSMenuItem(title: title, action: #selector(removeWorktreeFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = worktree.path
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(actionItem("Quit StorageWatch", #selector(NSApplication.terminate(_:)), key: "q"))
    }

    private func actionItem(_ title: String, _ selector: Selector, key: String, mask: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : mask
        item.target = self
        return item
    }

    // MARK: - Actions

    @objc private func showWindow() {
        if window == nil {
            let hosting = NSHostingView(rootView: ContentView().environment(model))
            let created = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1_020, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            created.contentView = hosting
            created.title = "StorageWatch"
            // Paper the window itself so the title bar matches the ledger page.
            created.backgroundColor = Ledger.paperNS
            created.titlebarAppearsTransparent = true
            created.isReleasedWhenClosed = false
            created.center()
            created.tabbingMode = .preferred
            created.setFrameAutosaveName("StorageWatchMainWindow")
            window = created
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showCleanTab() {
        showWindow()
        NotificationCenter.default.post(name: .storageWatchSelectCleanTab, object: nil)
    }

    @objc private func refreshNow() {
        Task { @MainActor in await model.refreshAll() }
    }

    @objc private func openTrash() {
        Trash.openInFinder()
    }

    @objc private func removeWorktreeFromMenu(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String,
              let worktree = model.worktreeScan.worktrees.first(where: { $0.path == path }) else { return }
        Task { @MainActor in await model.removeWorktree(worktree) }
    }
}

extension Notification.Name {
    static let storageWatchSelectCleanTab = Notification.Name("pt.trinkes.storagewatch.selectCleanTab")
}
