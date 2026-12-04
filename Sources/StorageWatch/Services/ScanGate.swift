import Foundation

// MARK: - Session memory of refusals
//
// macOS raises an access prompt for a protected folder, and if the app asks again the
// user is asked again — a prompt storm for every scan, every timer tick. So the first
// refusal in a session is remembered and that path (and everything under it) is never
// offered to `du` again until the user explicitly presses Rescan.

/// Paths the OS refused to let us read during this run of the app.
///
/// In-memory and keyed by path on purpose: nothing is persisted, so the next launch gets
/// one clean attempt (the user may have granted access in System Settings meanwhile), and
/// a path that was merely busy once cannot be blacklisted forever.
final class ScanDenials: @unchecked Sendable {
    /// The process-wide registry the scanners share.
    static let shared = ScanDenials()

    private let lock = NSLock()
    private var reasons: [String: String] = [:]

    /// Remember that `path` was refused, with the wording that said so.
    func record(_ path: String, reason: String) {
        guard !path.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        reasons[Self.key(path)] = reason
    }

    /// The refusal recorded for `path` or for any of its ancestors — a directory we could
    /// not open has no readable children either.
    func reason(for path: String) -> String? {
        guard !path.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var candidate = Self.key(path)
        while true {
            if let reason = reasons[candidate] { return reason }
            let parent = (candidate as NSString).deletingLastPathComponent
            if parent == candidate || parent.isEmpty { return nil }
            candidate = parent
        }
    }

    func isDenied(_ path: String) -> Bool { reason(for: path) != nil }

    /// Every path remembered this session (tests and diagnostics).
    var deniedPaths: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(reasons.keys)
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return reasons.isEmpty
    }

    /// Forget every refusal — what an explicit Rescan does, so a folder the user has just
    /// granted is measured on the next pass.
    func clear() {
        lock.lock()
        defer { lock.unlock() }
        reasons.removeAll()
    }

    private static func key(_ path: String) -> String {
        path.hasSuffix("/") && path != "/" ? String(path.dropLast()) : path
    }
}

// MARK: - The gate in front of every size scan

/// The single place that decides whether a path may be measured, and remembers refusals.
///
/// Combines the two graceful-degradation rules: a protected folder the user has not
/// opted in to is never touched at all, and a path this session already failed on is
/// never tried again.
enum ScanGate {
    /// Measure one path through the session's denial memory.
    ///
    /// - Parameter measure: the measurement hook; tests inject a counter to prove a
    ///   denied path is never re-scanned.
    static func measure(
        _ path: String,
        folders: ProtectedFolderPolicy = ProtectedFolderPolicy(),
        denials: ScanDenials = .shared,
        using measure: @Sendable (String) -> SizeOutcome = { SizeMeasurer.measure(of: $0) }
    ) -> SizeOutcome {
        // An opted-out personal folder is skipped before anything reads it — no du,
        // and therefore no prompt.
        guard folders.allows(path) else { return .missing }
        // A refusal already remembered this session short-circuits the subprocess.
        if let reason = denials.reason(for: path) { return .denied(reason: reason) }
        let outcome = measure(path)
        if case .denied(let reason) = outcome { denials.record(path, reason: reason) }
        return outcome
    }

    /// Sizes for every immediate child of `root`, denial-aware: children already refused
    /// this session are reported without being measured again, and new refusals are
    /// remembered. Children in an opted-out personal folder are left out entirely.
    static func childOutcomes(
        of root: String,
        folders: ProtectedFolderPolicy = ProtectedFolderPolicy(),
        denials: ScanDenials = .shared
    ) -> [String: SizeOutcome] {
        // The directory itself may already be a known refusal — then do not start a pass.
        if let reason = denials.reason(for: root) { return [root: .denied(reason: reason)] }
        var out: [String: SizeOutcome] = [:]
        for (path, outcome) in SizeMeasurer.childOutcomes(of: root) {
            guard folders.allows(path) else { continue }
            if case .denied(let reason) = outcome { denials.record(path, reason: reason) }
            out[path] = outcome
        }
        return out
    }

    /// The state a row should show for `path` before any measurement is attempted.
    static func preflight(
        _ path: String,
        folders: ProtectedFolderPolicy = ProtectedFolderPolicy(),
        denials: ScanDenials = .shared
    ) -> AccessState {
        if folders.isDisabledRoot(path) { return .off }
        if denials.isDenied(path) { return .denied }
        return .ok
    }
}
