import Foundation

/// Disk-usage measurement. `du -sk` is the primary path (it is what the spec asks for
/// and it handles APFS clones/flags correctly); a native enumerator is used as a
/// fallback when `du` is missing, fails, or times out.
enum SizeMeasurer {
    /// Total bytes used by `path` (file or directory). Returns 0 when the path is absent.
    static func bytes(of path: String, timeout: TimeInterval = Shell.duTimeout) -> Int64 {
        guard !path.isEmpty else { return 0 }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }

        if let du = Tool.resolve("du") {
            let result = Shell.run(du, ["-sk", path], timeout: timeout)
            if result.didSucceed, let kb = parseDuKiloBytes(result.stdout) {
                return kb * 1024
            }
        }
        return nativeBytes(of: path)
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
        let normalized = (root as NSString).standardizingPath.hasSuffix("/")
            ? String((root as NSString).standardizingPath.dropLast())
            : (root as NSString).standardizingPath
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let kb = Int64(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            let path = String(parts[1])
            guard path != normalized else { continue }
            out[path] = kb * 1024
        }
        return out
    }

    /// Sizes for every immediate child of `root` using a single `du -k -d 1` pass.
    /// Falls back to per-child measurement when that fails.
    static func childBytes(of root: String, timeout: TimeInterval = Shell.duTimeout) -> [String: Int64] {
        guard FSPath.isDirectory(root) else { return [:] }
        if let du = Tool.resolve("du") {
            let result = Shell.run(du, ["-k", "-d", "1", root], timeout: timeout)
            if result.didSucceed {
                let parsed = parseDuDepthOne(result.stdout, root: root)
                if !parsed.isEmpty { return parsed }
            }
        }
        let kids = FSPath.children(of: root)
        var out: [String: Int64] = [:]
        for kid in kids { out[kid] = bytes(of: kid, timeout: timeout) }
        return out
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
}
