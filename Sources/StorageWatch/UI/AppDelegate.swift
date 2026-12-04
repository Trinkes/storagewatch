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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Notifier.requestAuthorization()
        buildStatusItem()
        model.onStatusTitleChanged = { [weak self] title in
            self?.statusItem?.button?.title = title
        }
        model.startMonitoring()
        statusItem?.button?.title = model.menuBarTitle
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
        item.button?.title = model.menuBarTitle
        // Terminal Ledger: the menu-bar item is monospaced text, no icon.
        item.button?.font = NSFont.monospacedSystemFont(
            ofSize: NSFont.menuBarFont(ofSize: 0).pointSize,
            weight: .regular
        )
        item.button?.toolTip = "StorageWatch — disk usage and space recovery"
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let headline = NSMenuItem(
            title: "\(ByteFormat.string(model.disk.freeBytes)) free of \(ByteFormat.string(model.disk.totalBytes))",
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
