import Foundation
import Testing
@testable import StorageWatch

/// Catalog shape and measurement against a scratch home directory. Nothing here reads
/// the real `~` caches: `home` is redirected and dynamic probes are disabled.
struct CacheCatalogTests {
    private func scratchHome() throws -> String {
        try TempBox("cache-home").path
    }

    @Test("every catalog path template expands under the given home")
    func pathsExpand() throws {
        let home = try scratchHome()
        #expect(!CacheCatalog.definitions.isEmpty)

        var seenIDs = Set<String>()
        for definition in CacheCatalog.definitions {
            #expect(seenIDs.insert(definition.id).inserted, "duplicate catalog id \(definition.id)")
            #expect(!definition.name.isEmpty)
            for template in definition.paths {
                #expect(template.hasPrefix("~"), "\(definition.id): \(template) should be written with a leading ~")
                let expanded = CacheCatalog.expand(template, home: home)
                #expect(expanded.hasPrefix(home + "/"))
                #expect(!expanded.contains("~"))
            }
        }
        // FSPath.expand uses the process home; the catalog's expansion takes it as
        // a parameter so a scratch home can be scanned.
        #expect(FSPath.expand("~/Library/Caches") == FSPath.home + "/Library/Caches")
        #expect(FSPath.expand("~") == FSPath.home)
        #expect(FSPath.expand("/absolute/path") == "/absolute/path")
        #expect(FSPath.canonical("/tmp").hasPrefix("/private/tmp"))
        #expect(FSPath.canonical(home) == home, "the fixture root is already canonical")
    }

    @Test("the catalog covers the tools this machine has")
    func catalogCoversExpectedTools() {
        let ids = Set(CacheCatalog.definitions.map(\.id))
        for required in [
            "uv", "pip", "poetry", "npm", "pnpm", "homebrew", "go-build", "cargo",
            "derived-data", "simulator-caches", "ios-device-support", "chrome-cache",
            "safari-cache", "playwright", "cypress", "puppeteer", "huggingface",
            "vscode-vsix", "docker-dangling", "trash",
        ] {
            #expect(ids.contains(required), "missing catalog entry \(required)")
        }
        // Safety tiers: the Trash and Docker entries are the ones that need special
        // handling in the UI.
        let safeCount = CacheCatalog.definitions.filter { $0.safety == .safe }.count
        #expect(safeCount > 5)
        #expect(CacheCatalog.definitions.first { $0.id == "trash" }?.kind == .trashFolder)
        #expect(CacheCatalog.definitions.first { $0.id == "docker-dangling" }?.kind == .dockerPrune)
        #expect(CacheCatalog.definitions.first { $0.id == "trash" }?.safety == .review)
    }

    @Test("entries whose paths are missing report zero bytes and drop out of quick clean")
    func missingPathsAreZeroAndExcluded() async throws {
        let home = try scratchHome()
        let entries = await CacheScanner.scan(
            options: .init(
                home: home,
                includeDocker: false,
                includeGeneric: false,
                allowDynamicProbes: false
            )
        )

        #expect(entries.count == CacheCatalog.definitions.count - 1) // docker excluded
        for entry in entries {
            #expect(entry.bytes == 0, "\(entry.id) should measure zero in an empty home")
            #expect(entry.exists == false, "\(entry.id) should not exist in an empty home")
            #expect(entry.reclaimableBytes == 0)
        }

        let quick = QuickClean.build(caches: entries, worktrees: [], localSnapshots: [])
        #expect(quick.items.isEmpty)
        #expect(quick.totalBytes == 0)
    }

    @Test("present cache directories are measured and counted")
    func presentPathsAreMeasured() async throws {
        let box = try TempBox("cache-present")
        try box.writeFile(".cache/uv/wheel-1", bytes: 4096)
        try box.writeFile(".cache/uv/wheel-2", bytes: 4096)
        try box.writeFile("Library/Developer/Xcode/DerivedData/Proj/Build.o", bytes: 8192)
        try box.writeFile("Library/Caches/com.example.App/blob", bytes: 8192)

        let entries = await CacheScanner.scan(
            options: .init(
                home: box.path,
                includeDocker: false,
                includeGeneric: false,
                allowDynamicProbes: false
            )
        )
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })

        let uv = try #require(byID["uv"])
        #expect(uv.exists)
        #expect(uv.bytes >= 4096)
        #expect(uv.safety == .safe)
        #expect(uv.lastModified != nil)

        let derived = try #require(byID["derived-data"])
        #expect(derived.exists)
        #expect(derived.bytes >= 8192)

        // A tool that is not installed falls back to path deletion.
        #expect(byID["cargo"]?.cleanCommand == nil)
        #expect(byID["cargo"]?.cleanerKind == .trashPaths)

        let quick = QuickClean.build(caches: entries, worktrees: [], localSnapshots: [])
        #expect(quick.totalBytes == uv.bytes + derived.bytes)
        #expect(Set(quick.items.map(\.id)) == Set(["quick:cache:uv", "quick:cache:derived-data"]))
        // Review-tier entries never appear in quick clean.
        #expect(!quick.items.contains { $0.name.contains("iOS Device Support") })
    }

    @Test("generic breakdown covers ~/Library/Caches children without double counting")
    func genericBreakdown() async throws {
        let box = try TempBox("cache-generic")
        try box.writeFile("Library/Caches/pip/wheel", bytes: 4096)          // covered by the pip entry
        try box.writeFile("Library/Caches/SomeApp/big", bytes: 16384)       // generic
        try box.writeFile("Library/Caches/OtherApp/blob", bytes: 8192)      // generic

        let entries = await CacheScanner.scan(
            options: .init(home: box.path, includeDocker: false, includeGeneric: true, genericLimit: 30, allowDynamicProbes: false)
        )
        let generic = entries.filter { $0.id.hasPrefix("generic:") }
        let genericNames = Set(generic.map(\.name))

        #expect(genericNames.contains("SomeApp (app cache)"))
        #expect(genericNames.contains("OtherApp (app cache)"))
        #expect(!genericNames.contains("pip (app cache)"), "pip is covered by a named entry")
        #expect(generic.allSatisfy { $0.safety == .review })
        // Generic entries are review-tier, so they never join quick clean.
        let quick = QuickClean.build(caches: entries, worktrees: [], localSnapshots: [])
        #expect(!quick.items.contains { $0.id.hasPrefix("quick:cache:generic:") })
    }

    @Test("generic breakdown honours the limit and sorts by size")
    func genericLimit() async throws {
        let box = try TempBox("cache-limit")
        for index in 0..<6 {
            // Sizes must differ by more than a filesystem block for the ranking to be
            // unambiguous.
            try box.writeFile("Library/Caches/App\(index)/blob", bytes: 65_536 * (index + 1))
        }
        let entries = await CacheScanner.scan(
            options: .init(home: box.path, includeDocker: false, includeGeneric: true, genericLimit: 3, allowDynamicProbes: false)
        )
        let generic = entries.filter { $0.id.hasPrefix("generic:") }
        #expect(generic.count == 3)
        #expect(generic.first?.name.hasPrefix("App5") == true)
        #expect(generic.map(\.bytes) == generic.map(\.bytes).sorted(by: >))
    }

    @Test("docker size strings parse")
    func dockerSizeParsing() {
        #expect(CacheScanner.parseDockerSize("1.24GB") == 1_240_000_000)
        #expect(CacheScanner.parseDockerSize("7.56MB") == 7_560_000)
        #expect(CacheScanner.parseDockerSize("512B") == 512)
        #expect(CacheScanner.parseDockerSize("3 KB") == 3_000)
        #expect(CacheScanner.parseDockerSize("") == 0)
        #expect(CacheScanner.parseDockerSize("n/a") == 0)
    }

    @Test("du output parsing")
    func duParsing() {
        #expect(SizeMeasurer.parseDuKiloBytes("12345\t/Users/x/y\n") == 12345)
        #expect(SizeMeasurer.parseDuKiloBytes("0\t/empty") == 0)
        #expect(SizeMeasurer.parseDuKiloBytes("garbage") == nil)
        #expect(SizeMeasurer.parseDuKiloBytes("") == nil)

        let depthOne = """
        400\t/home/Library/Caches
        100\t/home/Library/Caches/App
        300\t/home/Library/Caches/Big
        """
        let parsed = SizeMeasurer.parseDuDepthOne(depthOne, root: "/home/Library/Caches")
        #expect(parsed["/home/Library/Caches"] == nil)
        #expect(parsed["/home/Library/Caches/App"] == 102_400)
        #expect(parsed["/home/Library/Caches/Big"] == 307_200)
    }

    @Test("byte formatting")
    func formatting() {
        #expect(ByteFormat.string(0) == "0 B")
        #expect(ByteFormat.string(999) == "999 B")
        #expect(ByteFormat.string(1_000) == "1.0 KB")
        #expect(ByteFormat.string(12_400_000_000) == "12.4 GB")
        #expect(ByteFormat.string(1_500_000_000_000) == "1.5 TB")
    }
}
