import Foundation

// MARK: - What a scan found

/// How a size scan ended for one path.
///
/// The three cases are the whole point of denial-aware scanning. A *refused* path must
/// never be measured again in this session — every fresh attempt at a TCC-protected
/// folder can raise another access prompt — while a *missing* one is simply absent and
/// costs nothing to re-check. Printing `0 B` for either would be a lie about the disk.
enum SizeOutcome: Sendable, Equatable {
    case measured(Int64)
    /// EACCES/EPERM, or the "Operation not permitted" a denied TCC prompt produces.
    case denied(reason: String)
    case missing

    /// Bytes read, or 0 when nothing could be measured.
    var bytes: Int64 {
        if case .measured(let value) = self { return value }
        return 0
    }

    var isDenied: Bool {
        if case .denied = self { return true }
        return false
    }

    var isMeasured: Bool {
        if case .measured = self { return true }
        return false
    }

    /// The refusal wording, when this is a denial.
    var reason: String? {
        if case .denied(let reason) = self { return reason }
        return nil
    }
}

/// Disk-usage measurement. `du -sk` is the primary path (it is what the spec asks for
/// and it handles APFS clones/flags correctly); a native enumerator is used as a
/// fallback when `du` is missing, fails, or times out.
///
/// Every entry point classifies refusals as `SizeOutcome.denied` so callers can show a
/// `no access` row instead of a bogus size. `ScanGate` is what remembers them for the
/// session.
enum SizeMeasurer {
    /// The wording a refused read produces, from `du`, `ls`, or a Cocoa file error.
    /// Matched case-insensitively against a whole output line.
    static let permissionPhrases: [String] = [
        "operation not permitted",
        "permission denied",
        "not permitted",
        "don't have permission",
        "no permission",
        "access was denied",
        "is not allowed",
        "eacces",
        "eperm",
    ]

    /// Total bytes used by `path` (file or directory). Returns 0 when the path is absent
    /// or could not be read — use `measure(of:)` when the difference matters.
    static func bytes(of path: String, timeout: TimeInterval = Shell.duTimeout) -> Int64 {
        measure(of: path, timeout: timeout).bytes
    }

    /// Total bytes used by `path`, classified as measured / denied / missing.
    static func measure(of path: String, timeout: TimeInterval = Shell.duTimeout) -> SizeOutcome {
        guard !path.isEmpty else { return .missing }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return .missing }

        if let du = Tool.resolve("du") {
            let result = Shell.run(du, ["-sk", path], timeout: timeout)
            // A refusal outranks whatever number came back: a partial total from a tree
            // we could not fully read would be reported as if it were complete.
            if let reason = denialReason(in: result) { return .denied(reason: reason) }
            if result.didSucceed, let kb = parseDuKiloBytes(result.stdout) { return .measured(kb * 1024) }
        }
        return nativeOutcome(of: path)
    }

    /// Parse `du -sk` output: `"<kilobytes>\t<path>"`.
    static func parseDuKiloBytes(_ output: String) -> Int64? {
        for line in output.split(whereSeparator: \.isNewline) {
            let first = line.split(separator: "\t", maxSplits: 1).first ?? Substring(line)
            if let value = Int64(first.trimmingCharacters(in: .whitespaces)) { return value }
        }
        return nil
    }

    /// Parse `du -k -d 1 <root>` into `[childPath: bytes]`. The root's own summary
    /// line is dropped.
    static func parseDuDepthOne(_ output: String, root: String) -> [String: Int64] {
        var out: [String: Int64] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let kb = Int64(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            let path = String(parts[1])
            guard path != normalizedRoot(root) else { continue }
            out[path] = kb * 1024
        }
        return out
    }

    /// Parse `du`'s error output into `[path: the refusal line]`.
    ///
    /// `du` prints `du: <path>: <syscall>: <error>` (or `du: fts_read: <error>` when the
    /// failure is on the directory it was handed, which has no path of its own — that one
    /// is attributed to `root`). Only permission-style lines are collected; a plain
    /// "No such file or directory" is not a denial and stays out of the map.
    static func parseDuDenials(_ output: String, root: String) -> [String: String] {
        var out: [String: String] = [:]
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard isPermissionFailure(line) else { continue }
            let body = line.hasPrefix("du:")
                ? line.dropFirst("du:".count).trimmingCharacters(in: .whitespaces)
                : line
            let head = body.split(separator: ":", maxSplits: 1).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            // A path always starts with `/`; `fts_read` and friends do not.
            out[head.hasPrefix("/") ? head : root] = line
        }
        return out
    }

    /// True when a line of output is the wording of a refused read.
    static func isPermissionFailure(_ text: String) -> Bool {
        let lowered = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return !lowered.isEmpty && permissionPhrases.contains { lowered.contains($0) }
    }

    /// True when a thrown file error means "you may not read this".
    static func isPermissionFailure(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return ns.code == Int(EACCES) || ns.code == Int(EPERM) }
        if ns.domain == NSCocoaErrorDomain { return ns.code == NSFileReadNoPermissionError }
        return isPermissionFailure(ns.localizedDescription)
    }

    /// The first permission-style line in a subprocess run, searching stderr then stdout
    /// (`du` has been seen to send the TCC refusal either way).
    static func denialReason(in result: ShellResult) -> String? {
        for text in [result.stderr, result.stdout] {
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if isPermissionFailure(line) { return line }
            }
        }
        return nil
    }

    /// Sizes for every immediate child of `root` using a single `du -k -d 1` pass,
    /// each child classified. Children the pass refused to read come back as `.denied`
    /// rather than vanishing; when the pass yields nothing at all every child is measured
    /// individually.
    static func childOutcomes(of root: String, timeout: TimeInterval = Shell.duTimeout) -> [String: SizeOutcome] {
        guard FSPath.isDirectory(root) else { return [:] }
        var out: [String: SizeOutcome] = [:]
        if let du = Tool.resolve("du") {
            let result = Shell.run(du, ["-k", "-d", "1", root], timeout: timeout)
            for (path, bytes) in parseDuDepthOne(result.stdout, root: root) { out[path] = .measured(bytes) }
            for (path, reason) in parseDuDenials(result.stderr + result.stdout, root: root) {
                out[path] = .denied(reason: reason)
            }
            if !out.isEmpty { return out }
        }
        for child in FSPath.children(of: root) { out[child] = measure(of: child, timeout: timeout) }
        return out
    }

    /// Sizes for every immediate child of `root`, measured ones only.
    static func childBytes(of root: String, timeout: TimeInterval = Shell.duTimeout) -> [String: Int64] {
        var out: [String: Int64] = [:]
        for (path, outcome) in childOutcomes(of: root, timeout: timeout) where outcome.isMeasured {
            out[path] = outcome.bytes
        }
        return out
    }

    /// Fallback: sum allocated sizes with a deep enumerator, reporting a refusal as such.
    static func nativeOutcome(of path: String) -> SizeOutcome {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return .missing }
        if !isDir.boolValue {
            guard let attrs = try? fm.attributesOfItem(atPath: path) else {
                return .denied(reason: "could not read \(path)")
            }
            return .measured(Int64((attrs[.size] as? Int64) ?? Int64((attrs[.size] as? Int) ?? 0)))
        }
        // An unopenable directory is a refusal, not an empty one: `contentsOfDirectory`
        // throws EACCES/EPERM where a genuinely empty folder returns no entries.
        do {
            _ = try fm.contentsOfDirectory(atPath: path)
        } catch {
            guard isPermissionFailure(error) else { return .measured(0) }
            return .denied(reason: error.localizedDescription)
        }
        return .measured(nativeBytes(of: path))
    }

    /// Fallback: sum allocated sizes with a deep enumerator.
    static func nativeBytes(of path: String) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: path)
            return (attrs?[.size] as? Int64) ?? Int64((attrs?[.size] as? Int) ?? 0)
        }
        guard let enumerator = fm.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]) else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// `root` with a trailing slash removed, the form `du` prints for the summary line.
    private static func normalizedRoot(_ root: String) -> String {
        let standardized = (root as NSString).standardizingPath
        return standardized.hasSuffix("/") && standardized != "/"
            ? String(standardized.dropLast())
            : standardized
    }
}
