import Foundation

/// Options controlling a headless report.
struct ReportOptions: Sendable {
    var scanRoots: [String] = AppSettings.default.expandedScanRoots
    var staleDays: Double = 7
    var includeCaches: Bool = true
    var includeWorktrees: Bool = true
    var includeQuickClean: Bool = true
    var preferTrashOverCommands: Bool = false
    var includeGenericCaches: Bool = true
    var genericCacheLimit: Int = 30
    var now: Date = Date()
    /// Protected personal folders the user opted in to (Settings → Protected folders).
    var folders: ProtectedFolderPolicy = ProtectedFolderPolicy()

    static func from(_ settings: AppSettings) -> ReportOptions {
        ReportOptions(
            scanRoots: settings.expandedScanRoots,
            staleDays: settings.staleDays,
            preferTrashOverCommands: settings.preferTrashOverCommands,
            includeGenericCaches: settings.includeGenericCacheBreakdown,
            genericCacheLimit: settings.genericCacheLimit,
            folders: settings.folderPolicy
        )
    }
}

/// Builds the full report shared by `--dump-json` and the GUI.
enum ReportBuilder {
    static func build(options: ReportOptions = ReportOptions()) async -> ScanReport {
        let started = Date()

        async let disk = DiskMonitor.statsWithSnapshots()
        async let caches = includeCacheTask(options)
        async let worktrees = includeWorktreeTask(options)

        let diskStats = await disk
        let cacheEntries = await caches
        let worktreeList = await worktrees

        let snapshots: [String]
        if AppEnvironment.isFake {
            snapshots = Fake.localSnapshots
        } else {
            snapshots = diskStats.snapshotCount > 0 ? await DiskMonitor.localSnapshots() : []
        }

        let quickClean: QuickCleanReport
        if options.includeQuickClean {
            quickClean = QuickClean.build(
                caches: cacheEntries,
                worktrees: worktreeList.worktrees,
                localSnapshots: snapshots,
                preferTrashOverCommands: options.preferTrashOverCommands
            )
        } else {
            quickClean = QuickCleanReport(
                items: [], totalBytes: 0,
                localSnapshotCount: snapshots.count, localSnapshots: snapshots,
                dockerAvailable: false
            )
        }

        return ScanReport(
            disk: diskStats,
            caches: cacheEntries,
            worktrees: worktreeList.worktrees,
            quickClean: quickClean,
            meta: ScanMeta(
                generatedAt: started,
                fake: AppEnvironment.isFake,
                version: AppEnvironment.version,
                durationMS: Int(Date().timeIntervalSince(started) * 1_000),
                machine: AppEnvironment.machineName
            )
        )
    }

    private static func includeCacheTask(_ options: ReportOptions) async -> [CacheEntry] {
        guard options.includeCaches else { return [] }
        return await CacheScanner.scan(
            options: .init(
                includeGeneric: options.includeGenericCaches,
                genericLimit: options.genericCacheLimit,
                now: options.now,
                preferTrashOverCommands: options.preferTrashOverCommands,
                folders: options.folders
            )
        )
    }

    private static func includeWorktreeTask(_ options: ReportOptions) async -> WorktreeScan {
        guard options.includeWorktrees else { return WorktreeScan(worktrees: [], totalBytes: 0, reclaimableBytes: 0) }
        return await WorktreeService.scan(
            options: .init(roots: options.scanRoots, staleDays: options.staleDays, now: options.now, folders: options.folders)
        )
    }
}

/// Command-line surface. `--dump-json` is the primary headless verification hook.
enum CLI {
    enum Action: Sendable, Equatable {
        case gui
        case dumpJSON
        case scan(section: String)
        case screenshot(tab: String, path: String)
        case samples
        case sampleNow
        case help
        case version
        case unknown(String)
    }

    static let usage = """
    StorageWatch — macOS storage manager

    Usage: StorageWatch [options]

    Options:
      --dump-json              Print the full report (disk, caches, worktrees, quick-clean) and exit 0.
      --scan <section>         Print one section: worktrees | caches | quickclean | disk
      --screenshot <tab> <path>
                               Render the themed window content offscreen to
                               <path>-light.png and <path>-dark.png, then exit 0.
                               Tabs: clean | caches | worktrees | explorer | history | settings
                               Screens: reclaim (the live Reclaim Progress panel,
                               frozen mid-run — use with --fake for a deterministic frame)
                               history in fake mode seeds four sample runs and a 60-day
                               trend into scratch files — the real history.json and
                               samples.jsonl are never written
                               Honours STORAGEWATCH_FAKE=1 for reproducible output.
      --samples                Print the stored trend samples (newest 20, JSON) and exit 0.
      --sample-now             Record one trend sample immediately and print it. Bypasses the
                               interval gate; fake mode writes a scratch file, never the
                               user's samples.jsonl.
      --fake                   Force fake mode (same as STORAGEWATCH_FAKE=1)
      --compact                Emit single-line JSON instead of pretty-printed
      --limit <n>              Cap the generic ~/Library/Caches breakdown at n entries (0 disables it)
      --stale-days <n>         Override the worktree idle threshold
      --version                Print the version and exit
      --help                   Show this help

    With no options the menu-bar app launches.
    """

    static func parse(_ arguments: [String]) -> [Action] {
        var actions: [Action] = []
        var index = 0
        let args = Array(arguments.dropFirst())
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--dump-json", "-j":
                actions.append(.dumpJSON)
            case "--scan":
                index += 1
                guard index < args.count else {
                    actions.append(.unknown("--scan requires a section"))
                    break
                }
                actions.append(.scan(section: args[index].lowercased()))
            case "--screenshot":
                index += 1
                guard index < args.count else {
                    actions.append(.unknown("--screenshot requires <tab> <path.png>"))
                    break
                }
                let tab = args[index].lowercased()
                index += 1
                guard index < args.count else {
                    actions.append(.unknown("--screenshot \(tab) requires an output path"))
                    break
                }
                actions.append(.screenshot(tab: tab, path: args[index]))
            case "--samples":
                actions.append(.samples)
            case "--sample-now":
                actions.append(.sampleNow)
            case "--fake":
                AppEnvironment.setFake(true)
            case "--compact":
                JSONOutput.pretty = false
            case "--limit":
                index += 1
                if index < args.count, let value = Int(args[index]) { JSONOutput.genericLimitOverride = value }
            case "--stale-days":
                index += 1
                if index < args.count, let value = Double(args[index]) { JSONOutput.staleDaysOverride = value }
            case "--help", "-h":
                actions.append(.help)
            case "--version", "-v":
                actions.append(.version)
            default:
                actions.append(.unknown(arg))
            }
            index += 1
        }
        return actions
    }

    /// Returns the process exit code.
    static func run(actions: [Action], settings: AppSettings) async -> Int32 {
        var options = ReportOptions.from(settings)
        if let limit = JSONOutput.genericLimitOverride {
            options.includeGenericCaches = limit > 0
            options.genericCacheLimit = limit
        }
        if let stale = JSONOutput.staleDaysOverride { options.staleDays = stale }

        for action in actions {
            switch action {
            case .help:
                FileHandle.standardOutput.write(Data((usage + "\n").utf8))
                return 0
            case .version:
                print("StorageWatch \(AppEnvironment.version)")
                return 0
            case .unknown(let argument):
                FileHandle.standardError.write(Data("StorageWatch: unknown argument \(argument)\n\n\(usage)\n".utf8))
                return 64
            case .dumpJSON:
                let report = await ReportBuilder.build(options: options)
                return JSONOutput.emit(report)
            case .scan(let section):
                return await emitSection(section, options: options)
            case .screenshot(let tab, let path):
                return await captureScreenshot(tab: tab, path: path)
            case .samples:
                return await emitSamples()
            case .sampleNow:
                return await sampleNow(options: options, settings: settings)
            case .gui:
                break
            }
        }
        return -1
    }

    /// Screens accepted by `--screenshot`: every tab plus the live Reclaim panel.
    static let screenshotScreens = ContentView.Tab.allCases.map { $0.rawValue.lowercased() } + ["reclaim"]

    /// How many samples `--samples` prints.
    static let samplesLimit = 20

    /// `--samples`: the trend log, newest last. Fake mode prints the seeded 60-day set so
    /// the shape (including a below-threshold dip) is visible without a real sampler.
    private static func emitSamples(limit: Int = samplesLimit) async -> Int32 {
        let records: [SampleRecord]
        if AppEnvironment.isFake {
            records = Fake.samples()
        } else {
            records = await SampleStore().read()
        }
        return JSONOutput.emit(Array(records.suffix(max(0, limit))))
    }

    /// `--sample-now`: one sample, taken through the same report the GUI and `--dump-json`
    /// use, so the item sizes are the existing size scan and nothing is walked twice. It
    /// still goes through `TrendSampler`, so the retention rule and the "an explicit request
    /// outranks `off`" rule live in exactly one place.
    @MainActor
    private static func sampleNow(options: ReportOptions, settings: AppSettings) async -> Int32 {
        let report = await ReportBuilder.build(options: options)
        let inputs = SampleInputs(
            freeBytes: report.disk.freeBytes,
            items: SamplePolicy.items(caches: report.caches, worktrees: report.worktrees)
        )
        // Fake mode never writes the user's real sample log.
        let store: SampleStore = AppEnvironment.isFake ? SampleStore.temporary() : SampleStore()
        let sampler = TrendSampler(store: store, interval: settings.sampleInterval)
        sampler.source = { _ in inputs }
        guard let record = await sampler.sample(trigger: .cli, force: true) else {
            FileHandle.standardError.write(Data("StorageWatch: could not write \(store.fileURL.path)\n".utf8))
            return 1
        }
        if AppEnvironment.isFake {
            FileHandle.standardError.write(Data("StorageWatch: fake mode — sample written to \(store.fileURL.path)\n".utf8))
        }
        return JSONOutput.emit(record)
    }

    /// `--screenshot`: visual verification of the Terminal Ledger theme (DESIGN.md).
    private static func captureScreenshot(tab: String, path: String) async -> Int32 {
        let written: [String]
        if tab == "reclaim" {
            // Not a tab: the Clean page taken over by the live Reclaim Progress panel.
            written = await ScreenshotRenderer.captureReclaim(to: path)
        } else if tab == "history" {
            // A tab, but with its own entry point: fake mode seeds the log into a scratch
            // file so the frame is reproducible without touching the real history.json.
            written = await ScreenshotRenderer.captureHistory(to: path)
        } else {
            guard let selection = ContentView.Tab.allCases.first(where: { $0.rawValue.lowercased() == tab }) else {
                let screens = screenshotScreens.joined(separator: " | ")
                FileHandle.standardError.write(Data("StorageWatch: unknown tab '\(tab)' (expected \(screens))\n".utf8))
                return 64
            }
            written = await ScreenshotRenderer.capture(tab: selection, to: path)
        }
        guard !written.isEmpty else {
            FileHandle.standardError.write(Data("StorageWatch: could not render \(path) (is a window server session available?)\n".utf8))
            return 1
        }
        for file in written {
            print(file)
        }
        return 0
    }

    private static func emitSection(_ section: String, options: ReportOptions) async -> Int32 {
        switch section {
        case "worktrees":
            let scan = options.includeWorktrees
                ? await WorktreeService.scan(options: .init(roots: options.scanRoots, staleDays: options.staleDays, now: options.now, folders: options.folders))
                : WorktreeScan(worktrees: [], totalBytes: 0, reclaimableBytes: 0)
            return JSONOutput.emit(WorktreeSection(worktrees: scan.worktrees, totalBytes: scan.totalBytes, reclaimableBytes: scan.reclaimableBytes))
        case "caches":
            let entries = await CacheScanner.scan(
                options: .init(
                    includeGeneric: options.includeGenericCaches,
                    genericLimit: options.genericCacheLimit,
                    now: options.now,
                    preferTrashOverCommands: options.preferTrashOverCommands,
                    folders: options.folders
                )
            )
            return JSONOutput.emit(CacheSection(caches: entries))
        case "quickclean", "quick":
            let report = await ReportBuilder.build(options: options)
            return JSONOutput.emit(report.quickClean)
        case "disk":
            let stats = await DiskMonitor.statsWithSnapshots()
            return JSONOutput.emit(DiskSection(disk: stats))
        default:
            FileHandle.standardError.write(Data("StorageWatch: unknown section '\(section)'. Use worktrees | caches | quickclean | disk\n".utf8))
            return 64
        }
    }
}

/// Mutable knobs set by argument parsing before the report runs.
enum JSONOutput {
    nonisolated(unsafe) static var pretty: Bool = true
    nonisolated(unsafe) static var genericLimitOverride: Int?
    nonisolated(unsafe) static var staleDaysOverride: Double?

    static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { formatting.insert(.prettyPrinted) }
        encoder.outputFormatting = formatting
        return try? encoder.encode(value)
    }

    static func emit<T: Encodable>(_ value: T) -> Int32 {
        guard let data = encode(value) else {
            FileHandle.standardError.write(Data("StorageWatch: failed to encode report\n".utf8))
            return 1
        }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
        return 0
    }
}

private struct WorktreeSection: Encodable {
    var worktrees: [WorktreeInfo]
    var totalBytes: Int64
    var reclaimableBytes: Int64
}

private struct CacheSection: Encodable {
    var caches: [CacheEntry]
}

private struct DiskSection: Encodable {
    var disk: DiskStats
}
