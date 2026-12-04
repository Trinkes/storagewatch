import Foundation

/// One `worktree` block from `git worktree list --porcelain`.
struct RawWorktree: Sendable, Equatable {
    var path: String
    var head: String
    var branch: String?
    var isBare: Bool
    var isDetached: Bool
    var locked: Bool
    var prunable: Bool
}

/// Discovers git repositories and classifies their linked worktrees.
enum WorktreeService {
    struct Options: Sendable {
        var roots: [String]
        var staleDays: Double = 7
        var now: Date = Date()
        var maxDepth: Int = 4
        var measureSizes: Bool = true
        /// Repositories inspected in parallel.
        var repoConcurrency: Int = 6
        /// Wall-clock allowance for `du` across the whole scan. Main checkouts are never
        /// measured (the spec says to gather per-worktree detail for linked worktrees only),
        /// which keeps a real scan of ~100 repositories inside a few seconds.
        var sizeBudget: TimeInterval = 120
        /// Personal folders the user opted in to. A scan root inside one that is switched
        /// off is skipped without being walked, so no access prompt is raised.
        var folders: ProtectedFolderPolicy = ProtectedFolderPolicy()

        static let `default` = Options(roots: ["~/projects"].map { FSPath.expand($0) })
    }

    /// Wall-clock guard so a pathological repository cannot stall the whole scan.
    private final class SizeBudget: @unchecked Sendable {
        private let deadline: Date
        private let lock = NSLock()
        private(set) var exhausted = false

        init(total: TimeInterval) {
            deadline = Date().addingTimeInterval(total)
        }

        /// True while there is time left to measure another worktree.
        func allow() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if Date() >= deadline { exhausted = true }
            return !exhausted
        }
    }

    /// Directory names never descended into during discovery — these dominate wall time
    /// and can never contain a worktree we care about.
    static let skippedDirectories: Set<String> = [
        "node_modules", ".git", ".venv", "venv", ".tox", "__pycache__", "target", "build",
        "dist", ".next", ".nuxt", ".cache", "vendor", ".gradle", ".mypy_cache", ".pytest_cache",
        "site-packages", ".terraform", ".bsp", ".sbt", "Pods", ".dart_tool", ".pub-cache",
        "Library", "Applications", "Desktop", "Documents", "Downloads", "Movies", "Music",
        "Pictures", "Public",
    ]

    // MARK: - Discovery

    /// Repositories (any directory containing `.git`, dir or file) under `roots`.
    static func discoverRepositories(
        roots: [String],
        maxDepth: Int = 4,
        folders: ProtectedFolderPolicy = ProtectedFolderPolicy()
    ) async -> [String] {
        await Blocking.value {
            var found: [String] = []
            var seen: Set<String> = []
            for rawRoot in roots {
                let root = FSPath.expand(rawRoot)
                // A root inside a switched-off personal folder is skipped whole.
                guard folders.allows(root), FSPath.isDirectory(root) else { continue }
                let canonicalRoot = FSPath.canonical(root)
                walk(from: canonicalRoot, depth: 0, maxDepth: maxDepth, folders: folders) { candidate in
                    if seen.insert(candidate).inserted { found.append(candidate) }
                }
            }
            return found.sorted()
        }
    }

    private static func walk(
        from directory: String,
        depth: Int,
        maxDepth: Int,
        folders: ProtectedFolderPolicy,
        visit: (String) -> Void
    ) {
        if depth > maxDepth { return }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { return }
        let sorted = entries.sorted()

        if sorted.contains(".git") {
            let gitPath = directory + "/.git"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: gitPath, isDirectory: &isDir) {
                visit(directory)
                return
            }
        }

        guard depth < maxDepth else { return }
        for entry in sorted where !skippedDirectories.contains(entry) {
            let path = directory + "/" + entry
            // Never descend into a personal folder the user has not opted in to.
            guard folders.allows(path) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            // Do not follow symlinks.
            let attrs = try? fm.attributesOfItem(atPath: path)
            if (attrs?[.type] as? FileAttributeType) == .typeSymbolicLink { continue }
            walk(from: path, depth: depth + 1, maxDepth: maxDepth, folders: folders, visit: visit)
        }
    }

    // MARK: - Porcelain parsing

    static func parseWorktreeList(_ output: String) -> [RawWorktree] {
        var results: [RawWorktree] = []
        var current: RawWorktree?

        func flush() {
            if var entry = current {
                if entry.branch == nil { entry.branch = entry.isDetached ? "detached HEAD" : nil }
                results.append(entry)
            }
            current = nil
        }

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix("worktree ") {
                flush()
                current = RawWorktree(
                    path: String(line.dropFirst("worktree ".count)),
                    head: "", branch: nil, isBare: false, isDetached: false, locked: false, prunable: false
                )
                continue
            }
            guard var entry = current else { continue }
            if line == "bare" {
                entry.isBare = true
            } else if line == "detached" {
                entry.isDetached = true
            } else if line == "locked" || line.hasPrefix("locked ") {
                entry.locked = true
            } else if line == "prunable" || line.hasPrefix("prunable ") {
                entry.prunable = true
            } else if line.hasPrefix("HEAD ") {
                entry.head = String(line.dropFirst(5))
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                if ref.hasPrefix("refs/heads/") {
                    entry.branch = String(ref.dropFirst("refs/heads/".count))
                } else {
                    entry.branch = (ref as NSString).lastPathComponent
                }
            }
            current = entry
        }
        flush()
        return results.filter { !$0.path.isEmpty }
    }

    // MARK: - Scan

    static func scan(options: Options) async -> WorktreeScan {
        if AppEnvironment.isFake {
            let worktrees = Fake.worktrees(now: options.now, staleDays: options.staleDays)
            return summarize(worktrees)
        }

        let repos = await discoverRepositories(roots: options.roots, maxDepth: options.maxDepth, folders: options.folders)
        let budget = SizeBudget(total: options.sizeBudget)

        let perRepository = await Parallel.map(repos, limit: max(1, options.repoConcurrency)) { repo in
            await scanRepository(repo, options: options, budget: budget)
        }

        var seenPaths: Set<String> = []
        var collected: [WorktreeInfo] = []
        for group in perRepository {
            for info in group where seenPaths.insert(info.path).inserted {
                collected.append(info)
            }
        }

        collected.sort { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            if lhs.isMain != rhs.isMain { return !lhs.isMain }
            return lhs.path < rhs.path
        }
        return summarize(collected)
    }

    private static func summarize(_ worktrees: [WorktreeInfo]) -> WorktreeScan {
        WorktreeScan(
            worktrees: worktrees,
            totalBytes: worktrees.reduce(Int64(0)) { $0 + $1.sizeBytes },
            reclaimableBytes: worktrees.filter { $0.verdict == .safe }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        )
    }

    /// One repository: its `worktree list` plus per-worktree detail.
    private static func scanRepository(
        _ repo: String,
        options: Options,
        budget: SizeBudget
    ) async -> [WorktreeInfo] {
        let blocks = await porcelainBlocks(for: repo)
        guard !blocks.isEmpty else { return [] }
        let mainPath = blocks.first?.path ?? repo
        let linked = blocks.filter { $0.path != mainPath && !$0.isBare }

        // Only worth resolving when there is something to compare against.
        let defaultRef: String? = linked.isEmpty ? nil : await defaultBranch(of: mainPath, fallbackRepo: repo)

        var out: [WorktreeInfo] = []
        for block in blocks {
            if block.isBare { continue }
            let isMain = block.path == mainPath
            // Per the spec, detailed metrics (size, dirty, merge state) are gathered for
            // linked worktrees; main checkouts are listed as KEEP without measurement.
            let measure = options.measureSizes && !isMain && budget.allow()
            out.append(
                await inspect(
                    block,
                    repo: mainPath,
                    isMain: isMain,
                    defaultRef: defaultRef,
                    measureSize: measure,
                    options: options
                )
            )
        }
        return out
    }

    private static func porcelainBlocks(for repo: String) async -> [RawWorktree] {
        let result = await Shell.tool("git", ["-C", repo, "worktree", "list", "--porcelain"], timeout: Shell.gitTimeout)
        guard result.didSucceed else { return [] }
        return parseWorktreeList(result.stdout)
    }

    /// `origin/HEAD` when the remote is configured, else main/master, else the repo's own
    /// branch. Uses at most two subprocesses per repository.
    static func defaultBranch(of repo: String, fallbackRepo: String? = nil) async -> String? {
        for candidate in [repo, fallbackRepo].compactMap({ $0 }) {
            let symbolic = await Shell.tool(
                "git", ["-C", candidate, "symbolic-ref", "-q", "refs/remotes/origin/HEAD"],
                timeout: Shell.gitTimeout
            )
            if symbolic.didSucceed, !symbolic.trimmedOutput.isEmpty { return symbolic.trimmedOutput }
        }
        let priority = ["origin/main", "origin/master", "main", "master"]
        for candidate in [repo, fallbackRepo].compactMap({ $0 }) {
            let listing = await Shell.tool(
                "git",
                [
                    "-C", candidate, "for-each-ref", "--format=%(refname:lstrip=2)",
                    "refs/remotes/origin/main", "refs/remotes/origin/master",
                    "refs/heads/main", "refs/heads/master",
                ],
                timeout: Shell.gitTimeout
            )
            guard listing.didSucceed else { continue }
            let present = Set(
                listing.stdout.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            )
            if let pick = priority.first(where: { present.contains($0) }) { return pick }
        }
        return nil
    }

    private static func inspect(
        _ block: RawWorktree,
        repo: String,
        isMain: Bool,
        defaultRef: String?,
        measureSize: Bool,
        options: Options
    ) async -> WorktreeInfo {
        let path = block.path
        let exists = FSPath.exists(path)

        // Measured through the gate: a refusal is remembered for the session instead of
        // prompting again on the next scan, and a switched-off personal folder is never
        // read at all.
        let blocked = !options.folders.allows(path)
        let outcome: SizeOutcome
        if !exists || !measureSize || blocked {
            outcome = .missing
        } else {
            outcome = await Blocking.value { ScanGate.measure(path, folders: options.folders) }
        }
        let size = outcome.bytes
        let access: AccessState = outcome.isDenied ? .denied : (blocked ? .off : .ok)

        var headDate: Date?
        if !block.head.isEmpty {
            let log = await Shell.tool(
                "git", ["-C", path, "log", "-1", "--format=%ct", block.head],
                timeout: Shell.gitTimeout
            )
            if log.didSucceed, let epoch = Double(log.trimmedOutput) {
                headDate = Date(timeIntervalSince1970: epoch)
            }
        }
        let dirDate = FSPath.modificationDate(path)
        let newest = [headDate, dirDate].compactMap { $0 }.max()
        let idleDays = newest.map { max(0, options.now.timeIntervalSince($0) / 86_400) } ?? 0

        var dirty = false
        var dirtyUnknown = false
        if exists && !isMain {
            let status = await Shell.tool("git", ["-C", path, "status", "--porcelain"], timeout: Shell.gitTimeout)
            if status.didSucceed {
                dirty = !status.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } else {
                dirtyUnknown = true
            }
        }

        let merged: MergedState
        if isMain {
            merged = .unknown
        } else if let defaultRef, !block.head.isEmpty {
            merged = await mergeVerdict(repo: repo, head: block.head, defaultRef: defaultRef)
        } else {
            merged = .unknown
        }

        let verdictInput = ClassificationInput(
            isMain: isMain,
            dirty: dirty,
            dirtyUnknown: dirtyUnknown,
            merged: merged,
            locked: block.locked,
            prunable: block.prunable || !exists,
            idleDays: idleDays,
            staleDays: options.staleDays
        )
        let (verdict, reason) = classify(verdictInput)

        return WorktreeInfo(
            path: path,
            repo: repo,
            branch: block.branch ?? (block.isDetached ? "detached HEAD" : "unknown"),
            sizeBytes: size,
            dirty: dirty,
            merged: merged,
            verdict: verdict,
            reason: reason,
            idleDays: idleDays,
            locked: block.locked,
            prunable: block.prunable || !exists,
            isMain: isMain,
            headCommitDate: headDate,
            access: access
        )
    }

    /// merged → squash-merged → unmerged, using only read-only git commands.
    static func mergeVerdict(repo: String, head: String, defaultRef: String) async -> MergedState {
        let ancestor = await Shell.tool(
            "git", ["-C", repo, "merge-base", "--is-ancestor", head, defaultRef], timeout: Shell.gitTimeout
        )
        if ancestor.didSucceed { return .merged }
        // exit 1 legitimately means "not an ancestor"; anything else is an error.
        guard ancestor.launchError == nil, !ancestor.timedOut, ancestor.exitCode == 1 else { return .unknown }

        let cherry = await Shell.tool(
            "git", ["-C", repo, "cherry", defaultRef, head], timeout: Shell.gitTimeout
        )
        guard cherry.didSucceed else { return .unknown }
        let lines = cherry.stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if lines.isEmpty { return .merged }
        if lines.allSatisfy({ $0.hasPrefix("-") }) { return .squashMerged }
        return .unmerged
    }

    // MARK: - Classification

    struct ClassificationInput: Sendable {
        var isMain: Bool
        var dirty: Bool
        var dirtyUnknown: Bool = false
        var merged: MergedState
        var locked: Bool
        var prunable: Bool
        var idleDays: Double
        var staleDays: Double
    }

    static func classify(_ input: ClassificationInput) -> (WorktreeVerdict, String) {
        if input.isMain {
            return (.keep, "Main working copy — never removed by StorageWatch.")
        }
        var reasons: [String] = []
        if input.prunable { reasons.append("directory is missing (prunable)") }
        if input.locked { reasons.append("locked by git") }
        if input.dirty { reasons.append("has uncommitted changes") }
        if input.dirtyUnknown { reasons.append("could not read git status") }
        switch input.merged {
        case .merged: break
        case .squashMerged: break
        case .unmerged: reasons.append("branch is not merged into the default branch")
        case .unknown: reasons.append("could not determine merge state")
        }
        if input.idleDays <= input.staleDays {
            reasons.append(String(format: "active %.1f day(s) ago (needs > %.0f)", input.idleDays, input.staleDays))
        }
        guard reasons.isEmpty else {
            return (.review, reasons.joined(separator: "; "))
        }
        return (
            .safe,
            String(
                format: "Clean, %@ and idle for %.0f days.",
                input.merged == .squashMerged ? "squash-merged" : "merged",
                input.idleDays
            )
        )
    }

    // MARK: - Removal

    /// Removes a linked worktree by moving its directory to the Trash, then pruning
    /// the parent repository.
    ///
    /// Order matters and is deliberate: `git worktree remove` deletes the directory
    /// permanently (no Trash), which violates this app's safety model. So we
    /// `FileManager.trashItem` the directory first and let `git worktree prune`
    /// clean up the administrative record in the main repo afterwards.
    static func remove(
        worktree path: String,
        in repo: String,
        trasher: @escaping TrashOperation = { _ = try Trash.move($0) }
    ) async -> Result<Int64, Error> {
        let bytes = await Blocking.value { SizeMeasurer.bytes(of: path) }
        if FSPath.exists(path) {
            do {
                try trasher(path)
            } catch {
                return .failure(error)
            }
        }
        _ = await Shell.tool("git", ["-C", repo, "worktree", "prune"], timeout: Shell.gitTimeout)
        return .success(bytes)
    }
}

extension Shell {
    /// Budget for read-only git queries. Larger than `shortTimeout` because
    /// `git status` on a large working tree exceeds 5 s on this machine; every
    /// subprocess is still bounded.
    static let gitTimeout: TimeInterval = 15
}
