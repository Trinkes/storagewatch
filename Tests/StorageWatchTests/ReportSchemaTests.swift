import Foundation
import Testing
@testable import StorageWatch

/// The headless contract: `--dump-json` must emit the documented schema.
struct ReportSchemaTests {
    private func makeReport() -> ScanReport {
        let caches = Fake.caches()
        let worktrees = Fake.worktrees()
        let scan = WorktreeScan(
            worktrees: worktrees,
            totalBytes: worktrees.reduce(0) { $0 + $1.sizeBytes },
            reclaimableBytes: worktrees.filter { $0.verdict == .safe }.reduce(0) { $0 + $1.sizeBytes }
        )
        return ScanReport(
            disk: Fake.disk,
            caches: caches,
            worktrees: scan.worktrees,
            quickClean: QuickClean.build(
                caches: caches,
                worktrees: scan.worktrees,
                localSnapshots: Fake.localSnapshots
            ),
            meta: ScanMeta(
                generatedAt: Date(), fake: true, version: AppEnvironment.version,
                durationMS: 1, machine: "test"
            )
        )
    }

    private func jsonObject(_ report: ScanReport) throws -> [String: Any] {
        let data = try #require(JSONOutput.encode(report))
        let parsed = try JSONSerialization.jsonObject(with: data)
        return try #require(parsed as? [String: Any])
    }

    @Test("the report matches the documented top-level schema")
    func topLevelSchema() throws {
        let root = try jsonObject(makeReport())
        for key in ["disk", "caches", "worktrees", "quickClean", "meta"] {
            #expect(root[key] != nil, "missing top-level key \(key)")
        }

        let disk = try #require(root["disk"] as? [String: Any])
        for key in ["total", "free", "purgeable"] {
            #expect(disk[key] is NSNumber, "disk.\(key) must be a number")
        }

        let caches = try #require(root["caches"] as? [[String: Any]])
        #expect(!caches.isEmpty)
        for key in ["id", "name", "path", "bytes", "safety", "lastModified"] {
            #expect(caches.allSatisfy { $0[key] != nil }, "caches[] must carry \(key)")
        }
        #expect(Set(caches.compactMap { $0["safety"] as? String }).isSubset(of: ["safe", "review"]))

        let worktrees = try #require(root["worktrees"] as? [[String: Any]])
        #expect(!worktrees.isEmpty)
        for key in ["path", "repo", "branch", "sizeBytes", "dirty", "merged", "verdict", "reason", "idleDays"] {
            #expect(worktrees.allSatisfy { $0[key] != nil }, "worktrees[] must carry \(key)")
        }
        #expect(Set(worktrees.compactMap { $0["verdict"] as? String }).isSubset(of: ["safe", "review", "keep"]))

        let quick = try #require(root["quickClean"] as? [String: Any])
        #expect(quick["items"] is [[String: Any]])
        #expect(quick["totalBytes"] is NSNumber)
    }

    @Test("nil optionals are still emitted as JSON null so the schema is stable")
    func nilFieldsArePresent() throws {
        var entry = Fake.caches().first { $0.bytes == 0 } ?? Fake.caches()[0]
        entry.lastModified = nil
        entry.cleanCommand = nil
        entry.note = nil
        let data = try #require(JSONOutput.encode([entry]))
        let rows = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let row = try #require(rows.first)
        for key in ["id", "name", "path", "bytes", "safety", "lastModified", "cleanerKind", "exists"] {
            #expect(row[key] != nil, "\(key) must always be present")
        }
        #expect(row["lastModified"] is NSNull)

        var worktree = Fake.worktrees().first { !$0.isMain }!
        worktree.headCommitDate = nil
        let wtData = try #require(JSONOutput.encode([worktree]))
        let wtRows = try #require(JSONSerialization.jsonObject(with: wtData) as? [[String: Any]])
        let wtRow = try #require(wtRows.first)
        for key in ["path", "repo", "branch", "sizeBytes", "dirty", "merged", "verdict", "reason", "idleDays"] {
            #expect(wtRow[key] != nil, "\(key) must always be present")
        }
        #expect(wtRow["headCommitDate"] is NSNull)
    }

    @Test("the report round-trips through Codable")
    func roundTrip() throws {
        let report = makeReport()
        let data = try #require(JSONOutput.encode(report))
        let decoded = try JSONDecoder.settingsDecoding.decode(ScanReport.self, from: data)
        #expect(decoded.disk == report.disk)
        #expect(decoded.caches.count == report.caches.count)
        #expect(decoded.worktrees.count == report.worktrees.count)
        #expect(decoded.quickClean.totalBytes == report.quickClean.totalBytes)
        #expect(decoded.meta.fake == true)
    }

    @Test("quick-clean totals in the report equal the sum of its items")
    func quickCleanConsistency() throws {
        let report = makeReport()
        let total = report.quickClean.items.reduce(Int64(0)) { $0 + $1.bytes }
        #expect(report.quickClean.totalBytes == total)
        #expect(report.quickClean.items.allSatisfy { $0.bytes > 0 })
        // Everything offered by quick clean is either a safe cache or a safe worktree.
        var safeCacheIDs = Set(report.caches.filter { $0.safety == .safe && $0.reclaimableBytes > 0 && !$0.isTrash }.map { "quick:cache:\($0.id)" })
        // Dangling images are published under their own id.
        if report.caches.contains(where: { $0.id == "docker-dangling" && $0.reclaimableBytes > 0 }) {
            safeCacheIDs.insert("quick:docker")
        }
        let safeWorktrees = Set(report.worktrees.filter { $0.verdict == .safe }.map { "quick:worktree:\($0.path)" })
        for item in report.quickClean.items {
            #expect(safeCacheIDs.contains(item.id) || safeWorktrees.contains(item.id), "unexpected item \(item.id)")
        }
    }

    @Test("fake mode never reports negative or absurd sizes")
    func fakeSanity() {
        let caches = Fake.caches()
        #expect(caches.allSatisfy { $0.bytes >= 0 })
        #expect(caches.contains { $0.bytes > 1_000_000_000 })
        #expect(Fake.disk.freeBytes < Fake.disk.totalBytes)
        #expect(Fake.worktrees().contains { $0.verdict == .safe })
        #expect(Fake.worktrees().contains { $0.verdict == .review })
        #expect(Fake.worktrees().first?.verdict == .keep)
        #expect(Fake.explorerChildren(of: FSPath.home).first?.bytes ?? 0 > 0)
    }
}

/// CLI argument surface (no filesystem access).
@MainActor
struct CLITests {
    @Test("argument parsing")
    func parsing() {
        #expect(CLI.parse(["StorageWatch"]).isEmpty)
        #expect(CLI.parse(["StorageWatch", "--dump-json"]).count == 1)
        if case .dumpJSON? = CLI.parse(["StorageWatch", "--dump-json"]).first {} else { Issue.record("expected dumpJSON") }

        switch CLI.parse(["StorageWatch", "--scan", "worktrees"]).first {
        case .scan(let section)?: #expect(section == "worktrees")
        default: Issue.record("expected scan section")
        }
        switch CLI.parse(["StorageWatch", "--scan", "CACHES"]).first {
        case .scan(let section)?: #expect(section == "caches")
        default: Issue.record("expected caches section (case-insensitive)")
        }
        switch CLI.parse(["StorageWatch", "--bogus"]).first {
        case .unknown(let arg)?: #expect(arg == "--bogus")
        default: Issue.record("expected unknown")
        }
        #expect(CLI.parse(["StorageWatch", "--help"]).first == .help)
        #expect(CLI.parse(["StorageWatch", "--version"]).first == .version)
        #expect(CLI.parse(["StorageWatch", "--scan"]).contains(.unknown("--scan requires a section")))
    }

    @Test("report options default to the documented settings")
    func defaults() {
        let options = ReportOptions.from(.default)
        #expect(options.staleDays == 7)
        #expect(options.genericCacheLimit == 30)
        #expect(options.includeCaches && options.includeWorktrees && options.includeQuickClean)
        #expect(options.scanRoots.allSatisfy { !$0.hasPrefix("~") })
        #expect(options.scanRoots.contains { $0.hasSuffix("/projects") })
        #expect(AppSettings.default.scanRoots.contains { $0.contains(".claude/worktrees") })
        #expect(AppSettings.default.scanRoots.contains { $0.contains(".codex/worktrees") })
        #expect(AppSettings.default.alertThresholdBytes == 20_000_000_000)
    }

    @Test("settings persist and reload from a scratch defaults suite")
    func settingsPersistence() {
        let suiteName = "pt.trinkes.storagewatch.test.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else { Issue.record("no suite"); return }
        defer { suite.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: suite)
        #expect(store.settings == AppSettings.default)
        store.update { settings in
            settings.staleDays = 21
            settings.alertThresholdBytes = 5_000_000_000
            settings.scanRoots = ["~/repos"]
            settings.preferTrashOverCommands = true
        }

        let reloaded = SettingsStore(defaults: suite)
        #expect(reloaded.settings.staleDays == 21)
        #expect(reloaded.settings.alertThresholdBytes == 5_000_000_000)
        #expect(reloaded.settings.scanRoots == ["~/repos"])
        #expect(reloaded.settings.preferTrashOverCommands == true)
        #expect(reloaded.settings.expandedScanRoots.first?.hasPrefix("~") == false)
    }
}

/// Explorer listing behaviour against a temp directory.
struct ExplorerTests {
    @Test("children are measured and sorted descending")
    func children() async throws {
        let box = try TempBox("explorer")
        try box.writeFile("small/file", bytes: 65_536)
        try box.writeFile("big/file", bytes: 1_048_576)
        try box.writeFile("loose.txt", bytes: 4_194_304)
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: box.path).appendingPathComponent("empty-dir"),
            withIntermediateDirectories: true
        )

        let nodes = await ExplorerService.children(of: box.path, concurrency: 2)
        #expect(nodes.count == 4)
        let sizes = nodes.map(\.bytes)
        #expect(sizes == sizes.sorted(by: >), "rows must be sorted largest-first")
        #expect(nodes.first?.name == "loose.txt")
        #expect(nodes.first!.bytes >= 4_194_304)
        #expect(nodes.first?.isDirectory == false)
        #expect(nodes.contains { $0.name == "empty-dir" && $0.isDirectory })
        #expect(nodes.contains { $0.name == "big" && $0.isDirectory })
        #expect(nodes.allSatisfy { $0.path.hasPrefix(box.path) })
        #expect(nodes.allSatisfy { !$0.name.isEmpty })
    }

    @Test("breadcrumbs walk from the volume root")
    func breadcrumbs() {
        let crumbs = ExplorerService.breadcrumbs(for: "/System/Volumes/Data/Users/dev/project")
        #expect(crumbs.first?.path == "/")
        #expect(crumbs.last?.path == "/System/Volumes/Data/Users/dev/project")
        #expect(crumbs.map(\.name) == ["/", "System", "Volumes", "Data", "Users", "dev", "project"])
        // "~" expands to /Users/<name> -> root + two components.
        #expect(ExplorerService.breadcrumbs(for: "~").count == 3)
        #expect(ExplorerService.breadcrumbs(for: "/").count == 1)
    }

    @Test("the cache stores, serves and invalidates listings")
    func cache() async {
        let store = ExplorerCache()
        let node = ExplorerNode(path: "/a/b", name: "b", bytes: 10, isDirectory: true, isSymbolicLink: false, childCount: nil, modified: nil)
        #expect(await store.nodes(for: "/a") == nil)
        await store.store([node], for: "/a")
        #expect(await store.nodes(for: "/a")?.count == 1)
        await store.invalidate("/a")
        #expect(await store.nodes(for: "/a") == nil)

        await store.store([node], for: "/a")
        await store.store([node], for: "/a/b")
        await store.store([node], for: "/other")
        await store.invalidate("/a")
        #expect(await store.nodes(for: "/a") == nil)
        #expect(await store.nodes(for: "/a/b") == nil)
        #expect(await store.nodes(for: "/other") != nil)
        await store.removeAll()
        #expect(await store.nodes(for: "/other") == nil)
    }

    @Test("trashing a missing path fails as a value, never a crash")
    func trashMissing() {
        if case .success = Trash.attempt("/definitely/not/here/sw-test") {
            Issue.record("trashing a missing path must fail")
        }
        let box = try? TempBox("trash")
        if let box {
            let file = try? box.writeFile("victim", bytes: 16)
            #expect(file != nil)
        }
    }
}
