import Foundation

/// First-launch flags, persisted in `UserDefaults`.
///
/// Deliberately not part of `AppSettings`: a setting is something the user configures,
/// a flag is something the app remembers for itself. Each key is written once and never
/// cleared, so a notice appears exactly once ever — not once per launch.
@MainActor
final class OnboardingStore {
    /// Set the first time the Clean tab's scan-scope line is dismissed.
    private static let scanNoticeKey = "pt.trinkes.storagewatch.onboarding.scanNoticeSeen"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// A store backed by a throwaway suite, for tests and for fake-mode screenshots.
    static func temporary() -> OnboardingStore {
        OnboardingStore(
            defaults: UserDefaults(suiteName: "pt.trinkes.storagewatch.onboarding.\(UUID().uuidString)") ?? .standard
        )
    }

    /// True until the user has seen and dismissed the first-launch line.
    var hasSeenScanNotice: Bool { defaults.bool(forKey: Self.scanNoticeKey) }

    /// Records that the line was shown and dismissed — it never comes back.
    func markScanNoticeSeen() { defaults.set(true, forKey: Self.scanNoticeKey) }

    /// The line the Clean tab prints on first launch only.
    static let scanNotice =
        "StorageWatch scans only known cache paths; personal folders stay off until you enable them."
}
