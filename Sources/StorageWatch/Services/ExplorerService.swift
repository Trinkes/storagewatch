import Foundation

/// Lazy drill-down size browser backend.
enum ExplorerService {
    /// Where the Explorer starts. `/System/Volumes/Data` is the writable volume root.
    static let defaultRoots: [String] = ["/System/Volumes/Data", "~"]

    static func expandRoot(_ raw: String) -> String { FSPath.expand(raw) }

    /// Children of `path` with sizes, sorted descending. Sizes are measured with
    /// `du -sk` per child, capped at `concurrency` in flight.
    ///
    /// Denial-aware: a child macOS refuses to read becomes a `no access` row and is never
    /// tried again this session, and a protected folder the user has not opted in to is
    /// shown as `off — enable` without a single read.
    static func children(
        of rawPath: String,
        concurrency: Int = 4,
        useCache: Bool = true,
        folders: ProtectedFolderPolicy = ProtectedFolderPolicy()
    ) async -> [ExplorerNode] {
        let path = FSPath.expand(rawPath)
        if AppEnvironment.isFake { return Fake.explorerChildren(of: path, folders: folders) }
        if let cached = await ExplorerCache.shared.nodes(for: path), useCache { return cached }

        // A switched-off personal folder is not listed at all — the row in its parent
        // already says `off — enable`, and descending would mean reading it.
        guard folders.allows(path) else { return [] }
        // Nor is one already refused this session: re-opening it would prompt again.
        if ScanDenials.shared.isDenied(path) { return [] }

        guard FSPath.isDirectory(path) else { return [] }
        let fm = FileManager.default
        let entries: [String]
        do {
            entries = try fm.contentsOfDirectory(atPath: path)
        } catch {
            // The listing itself was refused. Remember it, so Refresh does not ask again.
            if SizeMeasurer.isPermissionFailure(error) {
                ScanDenials.shared.record(path, reason: error.localizedDescription)
            }
            return []
        }

        let kids = entries
            .filter { !$0.isEmpty }
            .map { name in (path as NSString).appendingPathComponent(name) }

        let nodes = await Parallel.map(Array(Set(kids)), limit: max(1, concurrency)) { kid -> ExplorerNode in
            let name = (kid as NSString).lastPathComponent
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: kid, isDirectory: &isDir)
            let attrs = try? FileManager.default.attributesOfItem(atPath: kid)
            let isLink = (attrs?[.type] as? FileAttributeType) == .typeSymbolicLink
            let modified = FSPath.modificationDate(kid)

            // The folder itself is switched off — show it, never measure it.
            if folders.isDisabledRoot(kid) {
                return ExplorerNode(
                    path: kid, name: name, bytes: 0, isDirectory: isDir.boolValue,
                    isSymbolicLink: isLink, childCount: nil, modified: modified, access: .off
                )
            }

            let outcome: SizeOutcome = await Blocking.value {
                // `du -sk` on a symlink follows it; measure the link target like Finder does.
                ScanGate.measure(kid, folders: folders)
            }
            return ExplorerNode(
                path: kid,
                name: name,
                bytes: outcome.bytes,
                isDirectory: isDir.boolValue,
                isSymbolicLink: isLink,
                childCount: nil,
                modified: modified,
                access: outcome.isDenied ? .denied : .ok
            )
        }

        let sorted = nodes.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.name < rhs.name
        }
        await ExplorerCache.shared.store(sorted, for: path)
        return sorted
    }

    /// Breadcrumb components for `path`, each with the prefix to navigate to.
    static func breadcrumbs(for path: String) -> [(name: String, path: String)] {
        let expanded = FSPath.expand(path)
        let components = expanded.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var out: [(String, String)] = [("/", "/")]
        var accumulated = ""
        for component in components {
            accumulated += "/" + component
            out.append((component, accumulated))
        }
        return out
    }
}

/// In-memory cache of Explorer listings, invalidated on refresh or by path prefix.
actor ExplorerCache {
    static let shared = ExplorerCache()

    private var nodes: [String: [ExplorerNode]] = [:]
    private var stamps: [String: Date] = [:]
    private let ttl: TimeInterval = 300

    func nodes(for path: String) -> [ExplorerNode]? {
        guard let cached = nodes[path], let stamp = stamps[path],
              Date().timeIntervalSince(stamp) < ttl else { return nil }
        return cached
    }

    func store(_ values: [ExplorerNode], for path: String) {
        nodes[path] = values
        stamps[path] = Date()
    }

    /// Drop a path and everything beneath it.
    func invalidate(_ path: String) {
        for key in nodes.keys where key == path || key.hasPrefix(path + "/") {
            nodes[key] = nil
            stamps[key] = nil
        }
    }

    func removeAll() {
        nodes.removeAll()
        stamps.removeAll()
    }
}
