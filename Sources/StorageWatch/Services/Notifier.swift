import AppKit
import Foundation
import UserNotifications

/// Posts user notifications when free space drops below the alert threshold.
///
/// `UNUserNotificationCenter` only works from inside a real .app bundle, so the
/// menu-bar binary falls back to `NSUserNotification` when run bare (e.g. from
/// `swift run`), which is exactly what the spec asks for.
@MainActor
enum Notifier {
    private static var didRequestAuthorization = false
    private static var lastAlert: (identifier: String, date: Date)?

    static func requestAuthorization() {
        guard AppEnvironment.isBundled, !didRequestAuthorization else { return }
        didRequestAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Post an alert. `identifier` throttles repeats to once per 6 hours.
    static func notify(title: String, body: String, identifier: String) {
        if let last = lastAlert, last.identifier == identifier,
           Date().timeIntervalSince(last.date) < 6 * 3_600 {
            return
        }
        lastAlert = (identifier, Date())

        if AppEnvironment.isBundled {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        } else {
            postLegacy(title: title, body: body)
        }
    }

    @available(macOS, deprecated: 11.0, message: "Fallback path for unbundled runs")
    private static func postLegacy(title: String, body: String) {
        let notification = NSUserNotification()
        notification.title = title
        notification.informativeText = body
        NSUserNotificationCenter.default.deliver(notification)
    }

    /// Called by the disk monitor on every tick.
    static func evaluate(disk: DiskStats, thresholdBytes: Int64) {
        guard disk.freeBytes > 0, disk.freeBytes < thresholdBytes else { return }
        notify(
            title: "Disk almost full",
            body: "\(ByteFormat.string(disk.freeBytes)) free on \(disk.volumeName) (threshold \(ByteFormat.string(thresholdBytes))).",
            identifier: "pt.trinkes.storagewatch.lowdisk"
        )
    }
}
