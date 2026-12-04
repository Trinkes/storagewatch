import Foundation

/// Static catalog of known caches plus the logic that turns it into measured entries.
///
/// Every `path` here is written with a leading `~` and expanded at scan time, so the
/// catalog is testable against a scratch home directory.
enum CacheCatalog {
    struct Definition: Sendable {
        let id: String
        let name: String
        /// Path templates; the first existing one is the display path.
        let paths: [String]
        let safety: Safety
        /// Bare tool name (resolved through `Tool`) or nil for pure path deletion.
        let tool: String?
        let arguments: [String]
        let kind: CleanerKind
        let note: String?

        init(
            id: String,
            name: String,
            paths: [String],
            safety: Safety,
            tool: String? = nil,
            arguments: [String] = [],
            kind: CleanerKind = .command,
            note: String? = nil
        ) {
            self.id = id
            self.name = name
            self.paths = paths
            self.safety = safety
            self.tool = tool
            self.arguments = arguments
            self.kind = kind
            self.note = note
        }
    }

    /// Children of `~/Library/Caches` already covered by a named entry; they are
    /// excluded from the generic per-app breakdown.
    static let genericRootRelative = "Library/Caches"

    static let definitions: [Definition] = [
        // MARK: Package managers
        Definition(
            id: "uv",
            name: "uv cache (Python packages)",
            paths: ["~/.cache/uv", "~/Library/Caches/uv"],
            safety: .safe,
            tool: "uv",
            arguments: ["cache", "clean"],
            note: "Rebuilt on next install; wheels are re-downloaded."
        ),
        Definition(
            id: "pip",
            name: "pip cache",
            paths: ["~/Library/Caches/pip", "~/.cache/pip"],
            safety: .safe,
            tool: "pip",
            arguments: ["cache", "purge"],
            note: "Falls back to trashing the cache directory when pip is unavailable."
        ),
        Definition(
            id: "poetry",
            name: "Poetry cache",
            paths: ["~/Library/Caches/pypoetry", "~/.cache/pypoetry"],
            safety: .safe,
            tool: "poetry",
            arguments: ["cache", "clear", "--all", "pypi"],
            note: "`poetry cache clear --all pypi`; trashing artifacts/ is the documented fallback."
        ),
        Definition(
            id: "npm",
            name: "npm cache",
            paths: ["~/.npm", "~/Library/Caches/npm"],
            safety: .safe,
            tool: "npm",
            arguments: ["cache", "clean", "--force"],
            note: "Verified tarballs are re-fetched on demand."
        ),
        Definition(
            id: "pnpm",
            name: "pnpm content-addressable store",
            paths: ["~/Library/pnpm/store", "~/.pnpm-store", "~/.local/share/pnpm/store"],
            safety: .safe,
            tool: "pnpm",
            arguments: ["store", "prune"],
            note: "Only removes packages unused by every project on the machine."
        ),
        Definition(
            id: "homebrew",
            name: "Homebrew downloads & cache",
            paths: ["~/Library/Caches/Homebrew"],
            safety: .safe,
            tool: "brew",
            arguments: ["cleanup", "-s"],
            note: "Path is taken from `brew --cache` when available."
        ),
        Definition(
            id: "go-build",
            name: "Go build cache",
            paths: ["~/Library/Caches/go-build", "~/.cache/go-build"],
            safety: .safe,
            tool: "go",
            arguments: ["clean", "-cache"],
            note: "Repopulated by the next build."
        ),
        Definition(
            id: "cargo",
            name: "Cargo registry cache",
            paths: ["~/.cargo/registry/cache", "~/.cargo/registry/src", "~/.cargo/registry/index"],
            safety: .safe,
            tool: nil,
            arguments: [],
            kind: .trashPaths,
            note: "Only listed when a Rust toolchain is present."
        ),

        // MARK: Xcode
        Definition(
            id: "derived-data",
            name: "Xcode DerivedData",
            paths: ["~/Library/Developer/Xcode/DerivedData"],
            safety: .safe,
            tool: nil,
            kind: .trashPaths,
            note: "Rebuilt when you next open each project."
        ),
        Definition(
            id: "simulator-caches",
            name: "Core Simulator caches",
            paths: ["~/Library/Developer/CoreSimulator/Caches"],
            safety: .safe,
            tool: nil,
            kind: .trashPaths
        ),
        Definition(
            id: "ios-device-support",
            name: "iOS Device Support symbols",
            paths: ["~/Library/Developer/Xcode/iOS DeviceSupport"],
            safety: .review,
            tool: nil,
            kind: .trashPaths,
            note: "Re-downloaded (slowly) the next time you attach that device."
        ),

        // MARK: Browsers & app caches
        Definition(
            id: "chrome-cache",
            name: "Google Chrome cache",
            paths: ["~/Library/Caches/Google/Chrome"],
            safety: .safe,
            tool: nil,
            kind: .trashPaths,
            note: "Close Chrome first. Bookmarks, passwords and history are untouched."
        ),
        Definition(
            id: "safari-cache",
            name: "Safari cache",
            paths: ["~/Library/Caches/com.apple.Safari"],
            safety: .review,
            tool: nil,
            kind: .trashPaths,
            note: "Safari may hold files open while running."
        ),
        Definition(
            id: "playwright",
            name: "Playwright browser binaries",
            paths: ["~/Library/Caches/ms-playwright", "~/.cache/ms-playwright"],
            safety: .review,
            tool: nil,
            kind: .trashPaths,
            note: "Restore with `npx playwright install`."
        ),
        Definition(
            id: "cypress",
            name: "Cypress binary cache",
            paths: ["~/Library/Caches/Cypress", "~/.cache/Cypress"],
            safety: .review,
            tool: nil,
            kind: .trashPaths,
            note: "Re-downloaded on the next `cypress install`."
        ),
        Definition(
            id: "puppeteer",
            name: "Puppeteer browser cache",
            paths: ["~/.cache/puppeteer", "~/Library/Caches/puppeteer"],
            safety: .review,
            tool: nil,
            kind: .trashPaths
        ),
        Definition(
            id: "huggingface",
            name: "Hugging Face model hub cache",
            paths: ["~/.cache/huggingface", "~/Library/Caches/huggingface"],
            safety: .review,
            tool: nil,
            kind: .trashPaths,
            note: "Deleting re-downloads multi-gigabyte models."
        ),
        Definition(
            id: "vscode-vsix",
            name: "VS Code cached extensions (VSIX)",
            paths: ["~/Library/Application Support/Code/CachedExtensionVSIXs"],
            safety: .safe,
            tool: nil,
            kind: .trashPaths,
            note: "Installers only — installed extensions keep working."
        ),

        // MARK: Docker
        Definition(
            id: "docker-dangling",
            name: "Docker dangling images",
            paths: [],
            safety: .safe,
            tool: "docker",
            arguments: ["image", "prune", "-f"],
            kind: .dockerPrune,
            note: "Requires a reachable Docker daemon."
        ),

        // MARK: Trash (never emptied programmatically)
        Definition(
            id: "trash",
            name: "Trash",
            paths: ["~/.Trash"],
            safety: .review,
            tool: nil,
            arguments: [],
            kind: .trashFolder,
            note: "StorageWatch only opens the Trash — it never empties it."
        ),
    ]

    /// Definitions whose cleaner is a maintainer command but which also have a
    /// path-based fallback (used when `preferTrashOverCommands` is on, or the tool is missing).
    static func expandedPaths(_ definition: Definition, home: String) -> [String] {
        definition.paths.map { expand($0, home: home) }
    }

    static func expand(_ template: String, home: String) -> String {
        guard template.hasPrefix("~") else { return template }
        if template == "~" { return home }
        return home + template.dropFirst(1)
    }

    /// Paths that the named entries already account for, so the generic breakdown
    /// does not double-count them.
    static func coveredChildNames(home: String) -> Set<String> {
        let genericRoot = (home as NSString).appendingPathComponent(genericRootRelative)
        var covered: Set<String> = []
        for definition in definitions {
            for path in expandedPaths(definition, home: home) {
                if path.hasPrefix(genericRoot + "/") {
                    let remainder = path.dropFirst(genericRoot.count + 1)
                    covered.insert(String(remainder.split(separator: "/").first ?? ""))
                }
            }
        }
        return covered
    }
}

/// Runs the catalog against a filesystem.
enum CacheScanner {
    struct Options: Sendable {
        var home: String = FSPath.home
        var includeDocker: Bool = true
        var includeGeneric: Bool = true
        var genericLimit: Int = 30
        var now: Date = Date()
        var preferTrashOverCommands: Bool = false
        /// When false, no informational subprocess is spawned (no `brew --cache`, no
        /// `docker image ls`). Tests point `home` at a scratch directory and turn this off
        /// so the real home is never read.
        var allowDynamicProbes: Bool = true
        /// Personal folders the user opted in to. Anything outside them is skipped before
        /// a single `du` runs, so the app never raises an access prompt on its own.
        var folders: ProtectedFolderPolicy = ProtectedFolderPolicy()
    }

    static func scan(options: Options = Options()) async -> [CacheEntry] {
        if AppEnvironment.isFake { return Fake.caches(now: options.now) }

        var definitions = CacheCatalog.definitions
        // Homebrew's cache directory is authoritative only at runtime.
        if options.allowDynamicProbes, let brewCache = await homebrewCacheDir() {
            if let index = definitions.firstIndex(where: { $0.id == "homebrew" }) {
                var entry = definitions[index]
                entry = CacheCatalog.Definition(
                    id: entry.id, name: entry.name, paths: [brewCache] + entry.paths,
                    safety: entry.safety, tool: entry.tool, arguments: entry.arguments,
                    kind: entry.kind, note: entry.note
                )
                definitions[index] = entry
            }
        }

        let relevant = definitions.filter {
            !($0.kind == .dockerPrune && !options.includeDocker)
        }
        var entries: [CacheEntry] = await Parallel.map(relevant, limit: 6) { definition in
            await measure(definition, options: options)
        }
        .compactMap { $0 }

        if options.includeGeneric {
            let generic = await genericBreakdown(options: options, existing: entries)
            entries.append(contentsOf: generic)
        }

        return entries.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.name < rhs.name
        }
    }

    /// `brew --cache` (5 s budget). Returns nil when brew is missing or unresponsive.
    private static func homebrewCacheDir() async -> String? {
        guard Tool.isAvailable("brew") else { return nil }
        let result = await Shell.tool("brew", ["--cache"], timeout: Shell.shortTimeout)
        guard result.didSucceed else { return nil }
        let path = result.trimmedOutput
        return path.hasPrefix("/") ? path : nil
    }

    private static func measure(_ definition: CacheCatalog.Definition, options: Options) async -> CacheEntry? {
        if definition.kind == .dockerPrune {
            guard options.allowDynamicProbes else { return nil }
            return await dockerEntry(definition: definition)
        }

        let paths = CacheCatalog.expandedPaths(definition, home: options.home)
        // A personal folder the user has not opted in to is skipped entirely: no `stat`
        // walk, no `du`, no prompt. The row still appears, as `off — enable`.
        let blocked = paths.filter { !options.folders.allows($0) }
        let present = paths.filter { options.folders.allows($0) && FSPath.exists($0) }
        let displayPath = present.first ?? paths.first ?? ""

        var bytes: Int64 = 0
        var refused = false
        if !present.isEmpty {
            let outcomes = await Parallel.map(present, limit: 4) { path in
                await Blocking.value { ScanGate.measure(path, folders: options.folders) }
            }
            for outcome in outcomes {
                if outcome.isDenied { refused = true }
                bytes += outcome.bytes
            }
        }
        // A refusal outranks the opt-in state: `no access` is the more urgent thing to say.
        let access: AccessState = refused ? .denied : (blocked.isEmpty ? .ok : .off)

        let lastModified = present.first.flatMap { FSPath.modificationDate($0) }
        let usesCommand = definition.kind == .command && definition.tool != nil && !options.preferTrashOverCommands
        var command: [String]?
        if usesCommand, let tool = definition.tool, let resolved = Tool.resolve(tool) {
            command = [resolved] + definition.arguments
        }

        let kind: CleanerKind = (command == nil) ? .trashPaths : .command

        return CacheEntry(
            id: definition.id,
            name: definition.name,
            path: displayPath,
            paths: paths,
            bytes: bytes,
            safety: definition.safety,
            lastModified: lastModified,
            cleanerKind: definition.kind == .trashFolder ? .trashFolder : kind,
            cleanCommand: command,
            requiresDaemon: false,
            exists: !present.isEmpty,
            note: definition.note,
            access: access
        )
    }

    /// Dangling Docker images. Every docker call is bounded by the 5 s timeout so an
    /// unreachable daemon degrades to a zero-size entry instead of hanging the scan.
    private static func dockerEntry(definition: CacheCatalog.Definition) async -> CacheEntry {
        var bytes: Int64 = 0
        var count = 0
        var note = definition.note ?? ""

        if !Tool.isAvailable("docker") {
            note = "docker CLI not installed."
        } else {
            let result = await Shell.tool(
                "docker",
                ["image", "ls", "-f", "dangling=true", "--format", "{{.Size}}"],
                timeout: Shell.shortTimeout
            )
            if result.timedOut {
                note = "Docker daemon did not answer within 5 s — skipped."
            } else if !result.didSucceed {
                note = "Docker daemon unreachable: \(result.trimmedError.isEmpty ? "exit \(result.exitCode)" : result.trimmedError)"
            } else {
                for line in result.stdout.split(whereSeparator: \.isNewline) {
                    bytes += parseDockerSize(String(line))
                    count += 1
                }
                note = count == 0
                    ? "No dangling images."
                    : "\(count) dangling image(s). Requires a reachable Docker daemon."
            }
        }

        let prune = Tool.resolve("docker").map { [$0] + definition.arguments }
        return CacheEntry(
            id: definition.id,
            name: definition.name,
            path: "~/Library/Containers/com.docker.docker",
            paths: [],
            bytes: bytes,
            safety: definition.safety,
            lastModified: nil,
            cleanerKind: .dockerPrune,
            cleanCommand: prune,
            requiresDaemon: true,
            exists: bytes > 0,
            note: note
        )
    }

    /// Parses Docker's human sizes ("1.24GB", "7.56MB", "512B").
    static func parseDockerSize(_ raw: String) -> Int64 {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let suffixIndex = text.firstIndex(where: { !$0.isNumber && $0 != "." }) else {
            return Int64(Double(text) ?? 0)
        }
        let number = Double(text[..<suffixIndex]) ?? 0
        let unit = String(text[suffixIndex...]).replacingOccurrences(of: " ", with: "")
        let multiplier: Double
        switch unit {
        case "TB", "T": multiplier = 1_000_000_000_000
        case "GB", "G": multiplier = 1_000_000_000
        case "MB", "M": multiplier = 1_000_000
        case "KB", "K": multiplier = 1_000
        case "B", "": multiplier = 1
        default: return 0
        }
        return Int64(number * multiplier)
    }

    /// Per-app breakdown of `~/Library/Caches`, top N by size, marked `review`.
    /// Uses one `du -k -d 1` pass instead of one subprocess per child. Children macOS
    /// refused to read are listed in `no access` state rather than dropped.
    private static func genericBreakdown(options: Options, existing: [CacheEntry]) async -> [CacheEntry] {
        let root = (options.home as NSString).appendingPathComponent(CacheCatalog.genericRootRelative)
        guard FSPath.isDirectory(root) else { return [] }

        let covered = CacheCatalog.coveredChildNames(home: options.home)
        let outcomes: [String: SizeOutcome] = await Blocking.value {
            ScanGate.childOutcomes(of: root, folders: options.folders)
        }

        // Only the immediate children of the generic root, and never a path a named
        // entry already accounts for.
        func isListed(_ path: String) -> Bool {
            guard path != root, (path as NSString).deletingLastPathComponent == root else { return false }
            return !covered.contains((path as NSString).lastPathComponent)
                && !existing.contains(where: { $0.paths.contains(path) })
        }

        let ranked = outcomes
            .filter { path, outcome in isListed(path) && outcome.isMeasured && outcome.bytes > 0 }
            .sorted { $0.value.bytes > $1.value.bytes }
            .prefix(max(0, options.genericLimit))

        var entries = ranked.map { path, outcome in
            genericEntry(path: path, bytes: outcome.bytes, access: .ok)
        }
        entries += outcomes
            .filter { path, outcome in isListed(path) && outcome.isDenied }
            .map { path, _ in genericEntry(path: path, bytes: 0, access: .denied) }
            .sorted { $0.name < $1.name }
        return entries
    }

    private static func genericEntry(path: String, bytes: Int64, access: AccessState) -> CacheEntry {
        let name = (path as NSString).lastPathComponent
        return CacheEntry(
            id: "generic:\(name)",
            name: "\(name) (app cache)",
            path: path,
            paths: [path],
            bytes: bytes,
            safety: .review,
            lastModified: FSPath.modificationDate(path),
            cleanerKind: .trashPaths,
            cleanCommand: nil,
            requiresDaemon: false,
            exists: true,
            note: "Per-app cache discovered under ~/Library/Caches. Review before removing.",
            access: access
        )
    }
}
