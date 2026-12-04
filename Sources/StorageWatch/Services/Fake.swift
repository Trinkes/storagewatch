import Foundation

/// Synthetic dataset used by `STORAGEWATCH_FAKE=1` and by the UI preview.
///
/// No subprocesses and no disk reads: every number is in-memory. Sizes mirror the
/// shape of a real developer machine so the UI and the JSON dump can be exercised
/// without touching the filesystem.
enum Fake {
    private static let gb: Int64 = 1_000_000_000
    private static let mb: Int64 = 1_000_000

    /// Sizes assigned to each catalog entry, keyed by catalog id.
    static let cacheSizes: [String: Int64] = [
        "uv": 7_800 * mb,
        "pip": 340 * mb,
        "poetry": 610 * mb,
        "npm": 720 * mb,
        "pnpm": 1_240 * mb,
        "homebrew": 2_900 * mb,
        "go-build": 1_100 * mb,
        "cargo": 0,
        "derived-data": 2_200 * mb,
        "simulator-caches": 480 * mb,
        "ios-device-support": 3_100 * mb,
        "chrome-cache": 1_900 * mb,
        "safari-cache": 260 * mb,
        "playwright": 1_050 * mb,
        "cypress": 640 * mb,
        "puppeteer": 310 * mb,
        "huggingface": 4_200 * mb,
        "vscode-vsix": 180 * mb,
        "docker-dangling": 3_400 * mb,
        "trash": 1_700 * mb,
    ]

    static let genericNames: [(String, Int64)] = [
        ("JetBrains", 2_490 * mb),
        ("BraveSoftware", 1_230 * mb),
        ("puccinialin", 1_060 * mb),
        ("CloudKit", 420 * mb),
        ("com.apple.Maps", 210 * mb),
        ("com.apple.dt.Xcode", 190 * mb),
        ("Slack", 160 * mb),
        ("Figma", 120 * mb),
    ]

    /// Catalog ids fake mode reports as **refused**, so the `no access` row design is
    /// visible in `--screenshot caches` without a real macOS denial. Safari's cache is
    /// the realistic example: `~/Library/Caches/com.apple.Safari` is a Full Disk Access
    /// domain, which is also what the row's `Grant…` button has to route to.
    static let deniedCacheIDs: Set<String> = ["safari-cache"]

    static func caches(now: Date = Date()) -> [CacheEntry] {
        var entries: [CacheEntry] = CacheCatalog.definitions.map { definition in
            var paths = definition.paths.map { CacheCatalog.expand($0, home: FSPath.home) }
            let refused = deniedCacheIDs.contains(definition.id)
            let bytes = refused ? 0 : (cacheSizes[definition.id] ?? 0)
            let isDocker = definition.kind == .dockerPrune
            if isDocker { paths = [CacheCatalog.expand("~/Library/Containers/com.docker.docker", home: FSPath.home)] }
            return CacheEntry(
                id: definition.id,
                name: definition.name,
                path: paths.first ?? "~/",
                paths: paths,
                bytes: bytes,
                safety: definition.safety,
                lastModified: now.addingTimeInterval(-Double(cacheAge(definition.id)) * 86_400),
                cleanerKind: definition.kind,
                cleanCommand: definition.tool.map { [$0] + definition.arguments },
                requiresDaemon: isDocker,
                // A refused folder is still there — the OS just would not read it.
                exists: refused || bytes > 0,
                note: isDocker
                    ? "Simulated: 4 dangling images (fake mode)."
                    : (refused ? "Simulated: macOS refused this read (fake mode)." : definition.note),
                access: refused ? .denied : .ok
            )
        }

        for (index, pair) in genericNames.enumerated() {
            entries.append(
                CacheEntry(
                    id: "generic:\(pair.0)",
                    name: "\(pair.0) (app cache)",
                    path: CacheCatalog.expand("~/Library/Caches/\(pair.0)", home: FSPath.home),
                    paths: [CacheCatalog.expand("~/Library/Caches/\(pair.0)", home: FSPath.home)],
                    bytes: pair.1,
                    safety: .review,
                    lastModified: now.addingTimeInterval(-Double(index + 1) * 43_000),
                    cleanerKind: .trashPaths,
                    cleanCommand: nil,
                    requiresDaemon: false,
                    exists: true,
                    note: "Simulated per-app cache (fake mode)."
                )
            )
        }

        return entries.sorted { $0.bytes > $1.bytes }
    }

    private static func cacheAge(_ id: String) -> Int {
        switch id {
        case "uv", "npm", "homebrew": return 2
        case "derived-data": return 5
        case "ios-device-support": return 120
        case "trash": return 9
        default: return 14
        }
    }

    /// A spread of verdicts: SAFE (merged + idle), SAFE (squash-merged), REVIEW (dirty),
    /// REVIEW (unmerged), REVIEW (recent) and the KEEP main worktree.
    static func worktrees(now: Date = Date(), staleDays: Double = 7) -> [WorktreeInfo] {
        let main = WorktreeInfo(
            path: CacheCatalog.expand("~/projects/acme-monorepo", home: FSPath.home),
            repo: CacheCatalog.expand("~/projects/acme-monorepo", home: FSPath.home),
            branch: "main",
            sizeBytes: 3_400 * mb,
            dirty: false,
            merged: .unknown,
            verdict: .keep,
            reason: "Main working copy — never removed by StorageWatch.",
            idleDays: 0.2,
            locked: false,
            prunable: false,
            isMain: true,
            headCommitDate: now.addingTimeInterval(-0.2 * 86_400)
        )

        var out: [WorktreeInfo] = [main]

        let specs: [(name: String, branch: String, size: Int64, idle: Double, dirty: Bool, merged: MergedState, locked: Bool)] = [
            ("acme-monorepo-payments", "feat/payments", 2_900 * mb, 21, false, .merged, false),
            ("widget-service-priority-queue", "feat/priority-queue", 1_600 * mb, 12, false, .squashMerged, false),
            ("playground-spike", "spike/vector-search", 900 * mb, 40, true, .merged, false),
            ("northwind-hotfix", "hotfix/timeout", 640 * mb, 30, false, .unmerged, false),
            ("atlas-checkout", "chore/atlas-checkout", 480 * mb, 2, false, .merged, false),
            ("orbit-app-release", "release/2.4", 1_100 * mb, 18, false, .merged, true),
        ]

        for spec in specs {
            let path = CacheCatalog.expand("~/projects/\(spec.name)", home: FSPath.home)
            let input = WorktreeService.ClassificationInput(
                isMain: false,
                dirty: spec.dirty,
                merged: spec.merged,
                locked: spec.locked,
                prunable: false,
                idleDays: spec.idle,
                staleDays: staleDays
            )
            let (verdict, reason) = WorktreeService.classify(input)
            out.append(
                WorktreeInfo(
                    path: path,
                    repo: main.path,
                    branch: spec.branch,
                    sizeBytes: spec.size,
                    dirty: spec.dirty,
                    merged: spec.merged,
                    verdict: verdict,
                    reason: reason,
                    idleDays: spec.idle,
                    locked: spec.locked,
                    prunable: false,
                    isMain: false,
                    headCommitDate: now.addingTimeInterval(-spec.idle * 86_400)
                )
            )
        }
        return out.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    static var disk: DiskStats {
        DiskStats(
            totalBytes: 460 * gb,
            freeBytes: 6_100 * mb,
            purgeableBytes: 2_400 * mb,
            volumeName: "Macintosh HD",
            mountPoint: DiskMonitor.defaultMount,
            snapshotCount: 3
        )
    }

    /// A 60-day free-space trend: 32 samples, one every ~42 hours, ending at the fake
    /// volume's current 6.1 GB so the chart and the status bar agree.
    ///
    /// The line declines in a sawtooth (space fills up, a reclaim takes a bite out of it)
    /// and the last three samples fall below the 20 GB alert threshold — the single dip the
    /// trend chart prints in vermilion. Deterministic: no randomness, no clock skew beyond
    /// the `now` the caller passes.
    static func samples(now: Date = Date()) -> [SampleRecord] {
        let points = 32
        let step = (60.0 * 86_400) / Double(points - 1)
        let dipStart = points - 3
        let dipBytes: [Int64] = [18_400 * mb, 11_400 * mb, disk.freeBytes]
        var out: [SampleRecord] = []
        out.reserveCapacity(points)
        for index in 0..<points {
            let free: Int64
            if index >= dipStart {
                free = dipBytes[index - dipStart]
            } else {
                let progress = Double(index) / Double(dipStart - 1)
                let sawtooth = Double(index % 3) * 2.5
                free = Int64((46.0 - 20.0 * progress - sawtooth) * Double(gb))
            }
            out.append(
                SampleRecord(
                    t: now.addingTimeInterval(-Double(points - 1 - index) * step),
                    free: free,
                    items: sampleItems(index: index, points: points)
                )
            )
        }
        return out
    }

    /// Item sizes for one seeded sample. Sizes wobble deterministically, and the uv cache
    /// collapses over the last three samples — the shape a reclaim leaves behind.
    private static func sampleItems(index: Int, points: Int) -> [String: Int64] {
        var items: [String: Int64] = [:]
        for (slot, id) in ["uv", "homebrew", "npm", "pnpm", "derived-data", "chrome-cache", "huggingface"].enumerated() {
            guard let full = cacheSizes[id] else { continue }
            let wobble = Double((index * 7 + slot * 13) % 24) / 24
            var bytes = Int64(Double(full) * (0.45 + 0.55 * wobble))
            if id == "uv", index > points - 4 { bytes = 180 * mb }
            items[id] = bytes
        }
        // A linked worktree, keyed by path exactly as the live sampler keys it.
        items[CacheCatalog.expand("~/projects/acme-monorepo-payments", home: FSPath.home)] = 2_900 * mb
        return items
    }

    static var localSnapshots: [String] {
        [
            "com.apple.TimeMachine.2026-12-01-091204.local",
            "com.apple.TimeMachine.2026-12-03-181522.local",
            "com.apple.TimeMachine.2026-12-04-051200.local",
        ]
    }

    static func explorerChildren(of path: String, folders: ProtectedFolderPolicy = ProtectedFolderPolicy()) -> [ExplorerNode] {
        let table: [String: [(String, Int64)]] = [
            "/System/Volumes/Data": [
                ("Users", 312 * gb),
                ("Applications", 41 * gb),
                ("System", 12 * gb),
                ("Library", 8 * gb),
                ("private", 4 * gb),
                ("opt", 2 * gb),
                ("usr", 9 * gb),
            ],
            FSPath.home: [
                ("Downloads", 16 * gb),
                ("Library", 12 * gb),
                (".cache", 9 * gb),
                ("projects", 7 * gb),
                (".local", 4 * gb),
                (".npm", 720 * mb),
                ("Movies", 300 * mb),
            ],
        ]
        let base = FSPath.expand(path)
        let rows = table[base] ?? [
            ("notes", 24 * mb),
            ("scratch", 8 * mb),
            ("archive", 140 * mb),
        ]
        return rows
            .map { name, bytes in
                let child = (base as NSString).appendingPathComponent(name)
                // A personal folder the user has not opted in to is shown, never measured.
                let off = folders.isDisabledRoot(child)
                return ExplorerNode(
                    path: child,
                    name: name,
                    bytes: off ? 0 : bytes,
                    isDirectory: true,
                    isSymbolicLink: false,
                    childCount: off ? nil : Int.random(in: 3...400),
                    modified: Date().addingTimeInterval(-Double.random(in: 0...30) * 86_400),
                    access: off ? .off : .ok
                )
            }
            .sorted { $0.bytes > $1.bytes }
    }

    /// Four runs, newest first: the shape of a log after a month of cleaning — a big
    /// multi-entry run, a run with one failed entry, a plain worktree prune and an older
    /// run that reclaimed nothing (no free-space stamps, because the build that wrote it
    /// did not capture them).
    static func history(now: Date = Date()) -> [HistoryRun] {
        [
            HistoryRun(
                timestamp: now.addingTimeInterval(-3 * 86_400),
                items: [
                    HistoryRemoval(id: "quick:cache:uv", name: "uv cache (Python packages)", path: "~/.cache/uv", bytes: 7_800 * mb, method: "uv cache clean", ok: true, error: nil),
                    HistoryRemoval(id: "quick:cache:derived-data", name: "Xcode DerivedData", path: "~/Library/Developer/Xcode/DerivedData", bytes: 2_200 * mb, method: "moved to Trash", ok: true, error: nil),
                ],
                bytesClaimed: 10_000 * mb,
                bytesMeasured: 9_640 * mb,
                freeBefore: 12 * gb,
                freeAfter: 21_640 * mb
            ),
            HistoryRun(
                timestamp: now.addingTimeInterval(-6 * 86_400 - 5 * 3_600),
                items: [
                    HistoryRemoval(id: "quick:cache:uv", name: "uv cache (Python packages)", path: "~/.cache/uv", bytes: 7_800 * mb, method: "uv cache clean", ok: true, error: nil),
                    HistoryRemoval(id: "quick:cache:homebrew", name: "Homebrew downloads", path: "~/Library/Caches/Homebrew", bytes: 2_900 * mb, method: "brew cleanup --prune=all", ok: true, error: nil),
                    HistoryRemoval(id: "quick:cache:chrome-cache", name: "Google Chrome cache", path: "~/Library/Caches/Google/Chrome", bytes: 1_900 * mb, method: "moved to Trash", ok: true, error: nil),
                    HistoryRemoval(id: "quick:cache:playwright", name: "Playwright browsers", path: "~/Library/Caches/ms-playwright", bytes: 1_050 * mb, method: "moved to Trash", ok: true, error: nil),
                    HistoryRemoval(id: "quick:cache:npm", name: "npm cache", path: "~/.npm/_cacache", bytes: 720 * mb, method: "npm cache clean --force", ok: true, error: nil),
                    HistoryRemoval(id: "quick:docker", name: "Docker dangling images", path: nil, bytes: 0, method: "docker prune", ok: false, error: "Cannot connect to the Docker daemon (is it running?)"),
                ],
                bytesClaimed: 17_770 * mb,
                bytesMeasured: 14_400 * mb,
                freeBefore: 6_100 * mb,
                freeAfter: 20_500 * mb
            ),
            HistoryRun(
                timestamp: now.addingTimeInterval(-11 * 86_400),
                items: [
                    HistoryRemoval(id: "quick:worktree:old", name: "old-worktree — feat/x", path: "~/projects/old-worktree", bytes: 2_900 * mb, method: "trashed, then git worktree prune", ok: true, error: nil),
                ],
                bytesClaimed: 2_900 * mb,
                bytesMeasured: 2_900 * mb,
                freeBefore: 9 * gb,
                freeAfter: 11_900 * mb
            ),
            HistoryRun(
                timestamp: now.addingTimeInterval(-18 * 86_400),
                items: [
                    HistoryRemoval(id: "quick:cache:pip", name: "pip cache", path: "~/Library/Caches/pip", bytes: 0, method: "pip cache purge", ok: true, error: nil),
                    HistoryRemoval(id: "quick:cache:safari-cache", name: "Safari cache", path: "~/Library/Caches/com.apple.Safari", bytes: 0, method: "moved to Trash", ok: true, error: nil),
                ],
                bytesClaimed: 0,
                bytesMeasured: nil,
                freeBefore: nil,
                freeAfter: nil
            ),
        ]
    }
}
