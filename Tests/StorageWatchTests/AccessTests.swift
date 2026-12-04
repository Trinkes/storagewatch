import Foundation
import Testing
@testable import StorageWatch

/// Thread-safe tally, so a test can prove a subprocess was never started.
final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func add() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

// MARK: - Denial-aware scanning

/// The three-way classification every size scan has to make.
struct SizeDenialTests {
    /// Real `du`/`ls` output from a denied TCC prompt and from plain POSIX refusals.
    @Test("permission wording is classified as a denial")
    func permissionWording() {
        for sample in [
            "du: /Users/dev/Desktop: Permission denied",
            "du: /Users/dev/Desktop: lstat: Operation not permitted",
            "du: fts_read: Operation not permitted",
            "du: /Users/dev/Documents/notes.md: Operation not permitted",
            "ls: /Users/dev/Downloads: Operation not permitted",
            "error: EACCES",
            "error: EPERM",
            "You don’t have permission to open the file “Music”.",
        ] {
            #expect(SizeMeasurer.isPermissionFailure(sample), "\(sample) should read as a denial")
        }
        for sample in [
            "du: /Users/dev/gone: No such file or directory",
            "du: invalid option -- Z",
            "1234\t/Users/dev/Library/Caches/uv",
            "",
            "du: warning: cannot stat something else",
        ] {
            #expect(!SizeMeasurer.isPermissionFailure(sample), "\(sample) is not a denial")
        }
    }

    @Test("the refusal line is found in a du run's output")
    func denialReasonFromRun() {
        func result(stdout: String = "", stderr: String = "", code: Int32 = 1) -> ShellResult {
            ShellResult(exitCode: code, stdout: stdout, stderr: stderr, timedOut: false, launchError: nil)
        }

        let denied = result(
            stdout: "64\t/Users/dev/Library/Caches/good\n",
            stderr: "du: /Users/dev/Library/Caches/bad: Permission denied\n"
        )
        #expect(SizeMeasurer.denialReason(in: denied) == "du: /Users/dev/Library/Caches/bad: Permission denied")

        // Some builds of du report the TCC refusal on stdout.
        #expect(
            SizeMeasurer.denialReason(in: result(stdout: "du: /Users/dev/Desktop: Operation not permitted\n"))
                == "du: /Users/dev/Desktop: Operation not permitted"
        )

        // A clean run, a timeout and a launch failure are not denials.
        #expect(SizeMeasurer.denialReason(in: result(stdout: "64\t/x\n", stderr: "", code: 0)) == nil)
        #expect(SizeMeasurer.denialReason(in: result(stderr: "du: No such file or directory")) == nil)
        #expect(SizeMeasurer.denialReason(in: ShellResult.unavailable) == nil)
    }

    @Test("du's depth-one denials are attributed to the path that failed")
    func depthOneDenials() {
        let output = """
        du: /Users/dev/Library/Caches/bad: Permission denied
        du: fts_read: Operation not permitted
        du: /Users/dev/Library/Caches/gone: No such file or directory
        """
        let denials = SizeMeasurer.parseDuDenials(output, root: "/Users/dev/Library/Caches")
        #expect(denials["/Users/dev/Library/Caches/bad"]?.contains("Permission denied") == true)
        // A refusal with no path of its own belongs to the directory the pass was given.
        #expect(denials["/Users/dev/Library/Caches"]?.contains("fts_read") == true)
        #expect(denials["/Users/dev/Library/Caches/gone"] == nil, "missing is not denied")
    }

    @Test("a directory the OS refuses to read measures as denied, not as zero")
    func realRefusal() throws {
        let box = try TempBox("denied-real")
        let root = box.path + "/Library/Caches"
        let good = try box.subdirectory("Library/Caches/good")
        try box.writeFile("Library/Caches/good/blob", bytes: 131_072)
        let bad = try box.subdirectory("Library/Caches/bad")
        try box.writeFile("Library/Caches/bad/blob", bytes: 131_072)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: bad.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bad.path) }
        // Running as root would let every read through, leaving nothing to classify.
        guard !FileManager.default.isReadableFile(atPath: bad.path) else { return }

        let denied = SizeMeasurer.measure(of: bad.path)
        #expect(denied.isDenied)
        #expect(denied.bytes == 0, "a refusal must never report a size")
        #expect(SizeMeasurer.measure(of: good.path).bytes > 0)
        #expect(SizeMeasurer.measure(of: root + "/absent") == .missing)
        #expect(SizeMeasurer.bytes(of: bad.path) == 0, "the legacy wrapper degrades to 0")

        // The one-pass depth-one listing keeps the readable child and names the refusal.
        let outcomes = SizeMeasurer.childOutcomes(of: root)
        #expect(outcomes[bad.path]?.isDenied == true)
        #expect((outcomes[good.path]?.bytes ?? 0) > 0)
    }

    @Test("a measured path is not remembered as a refusal")
    func successIsNotCached() throws {
        let box = try TempBox("denied-ok")
        try box.writeFile("Library/Caches/App/blob", bytes: 65_536)
        let path = box.path + "/Library/Caches/App"
        let denials = ScanDenials()

        let outcome = ScanGate.measure(path, denials: denials)
        #expect(outcome.bytes > 0)
        #expect(!denials.isDenied(path))
        // Every later pass measures it again, as it always did.
        #expect(ScanGate.measure(path, denials: denials).bytes > 0)
    }
}

/// The session memory that keeps macOS from prompting over and over.
struct ScanDenialCacheTests {
    @Test("a refused path is never measured again until an explicit rescan")
    func refusalIsRememberedForTheSession() throws {
        let path = "\(try TempBox("denials").path)/Library/Caches/App"
        let denials = ScanDenials()
        let duCalls = Tally()

        func pass() -> SizeOutcome {
            ScanGate.measure(path, denials: denials) { _ in
                duCalls.add()
                return .denied(reason: "du: \(path): Operation not permitted")
            }
        }

        #expect(pass().isDenied)
        #expect(pass().isDenied)
        #expect(pass().isDenied)
        // Three scans, one subprocess: the refusal is remembered, so no second prompt.
        #expect(duCalls.value == 1)
        #expect(denials.reason(for: path)?.contains("Operation not permitted") == true)

        // Pressing Rescan is the user asking again: one fresh attempt, then remembered.
        denials.clear()
        #expect(denials.isEmpty)
        #expect(pass().isDenied)
        #expect(duCalls.value == 2)
        #expect(pass().isDenied)
        #expect(duCalls.value == 2)
    }

    @Test("a refusal on a directory covers everything beneath it")
    func refusalsCoverSubtrees() throws {
        let box = try TempBox("denials-tree")
        let top = box.path + "/Desktop"
        let deep = top + "/2026/invoices.pdf"
        let denials = ScanDenials()
        let duCalls = Tally()

        denials.record(top, reason: "du: \(top): Operation not permitted")
        let outcome = ScanGate.measure(deep, denials: denials) { _ in
            duCalls.add()
            return .measured(4_096)
        }
        #expect(outcome.isDenied, "the parent was refused, so the child is not tried")
        #expect(duCalls.value == 0)
        #expect(denials.isDenied(deep))
        #expect(!denials.isDenied(box.path + "/Documents"))
    }

    @Test("a refused cache path becomes a no access row and is not measured again")
    func scannerSkipsRefusedPaths() async throws {
        let box = try TempBox("cache-denied")
        try box.writeFile(".cache/uv/wheel", bytes: 131_072)
        let uvPath = box.path + "/.cache/uv"
        // Stand in for a refusal recorded earlier in this session.
        ScanDenials.shared.record(uvPath, reason: "du: \(uvPath): Operation not permitted")

        let entries = await CacheScanner.scan(
            options: .init(home: box.path, includeDocker: false, includeGeneric: false, allowDynamicProbes: false)
        )
        let uv = try #require(entries.first { $0.id == "uv" })
        #expect(uv.access == .denied)
        // The files are really there — had `du` run, the size would not be zero.
        #expect(uv.bytes == 0)
        #expect(uv.exists, "a refused folder still exists")
        #expect(uv.reclaimableBytes == 0, "nothing unmeasured is reclaimable")
        // And the row says why, in the pane that can fix it.
        #expect(uv.access.hint(for: uv.path) != nil)

        // Nothing about it is offered to the one-click reclaim either.
        let quick = QuickClean.build(caches: entries, worktrees: [], localSnapshots: [])
        #expect(!quick.items.contains { $0.id == "quick:cache:uv" })
        // A sibling that was never refused still measures.
        let other = try #require(entries.first { $0.id == "pip" })
        #expect(other.access == .ok)
    }

    @Test("the access state round-trips through the published schema")
    func accessInSchema() throws {
        var entry = try #require(Fake.caches().first { $0.access == .denied })
        entry.note = nil
        let data = try #require(JSONOutput.encode([entry]))
        let rows = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(rows.first?["access"] as? String == "denied")

        // A dump written before the key existed decodes as measured normally.
        let legacy = Data("""
        [{"id":"uv","name":"uv","path":"/x","paths":["/x"],"bytes":10,"safety":"safe",
          "lastModified":null,"cleanerKind":"trashPaths","cleanCommand":null,
          "requiresDaemon":false,"exists":true,"note":null}]
        """.utf8)
        let decoded = try JSONDecoder.settingsDecoding.decode([CacheEntry].self, from: legacy)
        #expect(decoded.first?.access == .ok)
        #expect(decoded.first?.reclaimableBytes == 10)
    }

    @Test("fake mode shows one no access row so the design is visible in --screenshot")
    func fakeShowsNoAccess() throws {
        let caches = Fake.caches()
        let refused = caches.filter { $0.access == .denied }
        #expect(refused.count == 1)
        let row = try #require(refused.first)
        #expect(row.bytes == 0)
        #expect(row.exists)
        #expect(row.reclaimableBytes == 0)
        // Safari's cache is a Full Disk Access domain, which is what the Grant button needs
        // to route to.
        #expect(TCCPreferences.requiresFullDiskAccess(row.path))
        // The rest of the set still looks like a real machine.
        #expect(caches.filter { $0.access == .ok }.contains { $0.bytes > 1_000_000_000 })
        // The trend never samples an unmeasured entry.
        #expect(SamplePolicy.items(caches: caches, worktrees: []).keys.allSatisfy { $0 != row.id })
    }
}

// MARK: - Protected-folder opt-in

/// The opt-in policy: what is skipped, and what a skipped row says.
struct ProtectedFolderTests {
    private let home = "/Users/dev"

    @Test("all four personal folders are off by default and block their whole subtree")
    func defaultOff() {
        let folders = ProtectedFolderPolicy(home: home)
        #expect(AppSettings.default.protectedFolders.isEmpty)
        #expect(folders.enabled.isEmpty)
        #expect(Set(ProtectedFolder.allCases) == [.desktop, .documents, .downloads, .music])

        for folder in ProtectedFolder.allCases {
            let root = folder.path(home: home)
            #expect(root == home + "/" + folder.title)
            #expect(folders.blockedFolder(for: root) == folder)
            #expect(folders.blockedFolder(for: root + "/deep/inside") == folder)
            #expect(!folders.allows(root))
            #expect(folders.isDisabledRoot(root), "the folder itself shows `off — enable`")
            #expect(!folders.isDisabledRoot(root + "/deep"), "a descendant is simply unreachable")
            #expect(folders.disabledRootFolder(for: root) == folder)
        }

        // The app's own territory is untouched.
        #expect(folders.allows(home + "/Library/Caches/uv"))
        #expect(folders.allows(home + "/.cache"))
        #expect(folders.allows("/System/Volumes/Data/Applications"))
        #expect(folders.allows(""))
    }

    @Test("enabling one folder unblocks that folder only")
    func optingIn() {
        let folders = ProtectedFolderPolicy(enabled: [.downloads], home: home)
        #expect(folders.allows(home + "/Downloads/app.dmg"))
        #expect(!folders.isDisabledRoot(home + "/Downloads/app.dmg"))
        #expect(folders.blockedFolder(for: home + "/Desktop") == .desktop)
        #expect(folders.blockedFolder(for: home + "/Documents") == .documents)
        #expect(folders.blockedFolder(for: home + "/Music") == .music)
    }

    @Test("the same folder reached through the data-volume root is blocked too")
    func dataVolumePaths() {
        let folders = ProtectedFolderPolicy(home: home)
        #expect(folders.blockedFolder(for: "/System/Volumes/Data\(home)/Desktop") == .desktop)
        #expect(folders.isDisabledRoot("/System/Volumes/Data\(home)/Documents"))
        // A scratch home outside /Users has no data-volume alias to consider.
        let scratch = ProtectedFolderPolicy(home: "/tmp/sw-home")
        #expect(scratch.blockedFolder(for: "/tmp/sw-home/Desktop") == .desktop)
        #expect(scratch.blockedFolder(for: "/System/Volumes/Data/tmp/sw-home/Desktop") == nil)
    }

    @Test("the opt-ins persist like every other setting and tolerate an older file")
    func settingsPersistence() throws {
        var settings = AppSettings.default
        #expect(!settings.isAllowed(.desktop))
        settings.setAllowed(.downloads, true)
        settings.setAllowed(.music, true)
        settings.setAllowed(.downloads, false)
        settings.setAllowed(.downloads, true)
        // Stored in allCases order, so the persisted JSON is stable.
        #expect(settings.protectedFolders == [.downloads, .music])
        #expect(settings.isAllowed(.downloads))
        #expect(!settings.isAllowed(.desktop))
        #expect(settings.folderPolicy.enabled == [.downloads, .music])

        let data = try JSONEncoder.settingsEncoding.encode(settings)
        let back = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: data)
        #expect(back == settings)

        // A settings blob from before the toggles existed: everything personal stays off.
        let older = Data(#"{"staleDays":21,"scanRoots":["~/repos"],"sampleInterval":"6h"}"#.utf8)
        let legacy = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: older)
        #expect(legacy.protectedFolders.isEmpty)
        #expect(legacy.staleDays == 21)
        #expect(legacy.sampleInterval == .sixHours)
    }

    @Test("the Explorer shows an opted-out folder as off — enable and never measures it")
    func explorerShowsOff() async throws {
        let box = try TempBox("explorer-protected")
        try box.writeFile("Desktop/secret.pdf", bytes: 262_144)
        try box.writeFile("Library/Caches/thing/blob", bytes: 65_536)
        let folders = ProtectedFolderPolicy(home: box.path)

        let nodes = await ExplorerService.children(of: box.path, concurrency: 2, folders: folders)
        let desktop = try #require(nodes.first { $0.name == "Desktop" })
        #expect(desktop.access == .off)
        #expect(desktop.bytes == 0, "an off row carries no size — nothing was read")
        #expect(desktop.access.hint(for: desktop.path)?.contains("Protected folders") == true)
        #expect(nodes.first { $0.name == "Library" }?.access == .ok)
        #expect((nodes.first { $0.name == "Library" }?.bytes ?? 0) >= 65_536)

        // Descending into a switched-off folder yields nothing at all.
        #expect(await ExplorerService.children(of: box.path + "/Desktop", folders: folders).isEmpty)

        // Opting in makes it an ordinary, measured subtree (past the listing cache, which
        // the app invalidates when the policy changes).
        let on = ProtectedFolderPolicy(enabled: [.desktop], home: box.path)
        let enabled = await ExplorerService.children(of: box.path, concurrency: 2, useCache: false, folders: on)
        let row = try #require(enabled.first { $0.name == "Desktop" })
        #expect(row.access == .ok)
        #expect(row.bytes >= 262_144)
        #expect(!(await ExplorerService.children(of: box.path + "/Desktop", folders: on).isEmpty))
    }

    @Test("worktree discovery never walks an opted-out personal folder")
    func discoverySkipsProtectedRoots() async throws {
        let box = try TempBox("worktrees-protected")
        let repo = try box.subdirectory("Desktop/repos/app")
        try box.writeFile("Desktop/repos/app/README.md", bytes: 16)
        _ = try box.subdirectory("Desktop/repos/app/.git")

        let blocked = ProtectedFolderPolicy(home: box.path)
        #expect(await WorktreeService.discoverRepositories(roots: [repo.path], folders: blocked).isEmpty)

        let enabled = ProtectedFolderPolicy(enabled: [.desktop], home: box.path)
        let found = await WorktreeService.discoverRepositories(roots: [repo.path], folders: enabled)
        #expect(found.count == 1)
        #expect(found.first?.hasSuffix("Desktop/repos/app") == true)
    }

    @Test("a refused app cache keeps its row, in no access state")
    func genericBreakdownShowsRefusedChild() async throws {
        let box = try TempBox("cache-generic-denied")
        try box.writeFile("Library/Caches/Good/blob", bytes: 131_072)
        let bad = try box.subdirectory("Library/Caches/Bad")
        try box.writeFile("Library/Caches/Bad/blob", bytes: 131_072)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: bad.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bad.path) }
        guard !FileManager.default.isReadableFile(atPath: bad.path) else { return }

        let entries = await CacheScanner.scan(
            options: .init(
                home: box.path,
                includeDocker: false,
                includeGeneric: true,
                genericLimit: 30,
                allowDynamicProbes: false
            )
        )
        let generic = entries.filter { $0.id.hasPrefix("generic:") }
        let refused = try #require(generic.first { $0.id == "generic:Bad" })
        #expect(refused.access == .denied)
        #expect(refused.bytes == 0)
        #expect(refused.reclaimableBytes == 0)
        let readable = try #require(generic.first { $0.id == "generic:Good" })
        #expect(readable.access == .ok)
        #expect(readable.bytes > 0)
        // The refusal is remembered, so the next scan does not ask again.
        #expect(ScanDenials.shared.isDenied(bad.path))
    }
}

// MARK: - Row states and where to grant them

struct AccessStateTests {
    private let home = "/Users/dev"

    @Test("the row states use the spec's wording")
    func wording() {
        #expect(AccessState.denied.label == "no access")
        #expect(AccessState.off.label == "off — enable")
        #expect(AccessState.ok.label == nil)
        #expect(
            AccessState.denied.hint(for: home + "/Desktop", home: home)
                == "grant in System Settings → Privacy & Security → Files and Folders"
        )
        #expect(
            AccessState.denied.hint(for: home + "/Library/Mail", home: home)
                == "grant in System Settings → Privacy & Security → Full Disk Access"
        )
        #expect(AccessState.off.hint(for: home + "/Music")?.contains("Protected folders") == true)
        #expect(AccessState.ok.hint(for: home) == nil)
    }

    @Test("Grant opens the pane that can actually grant the path")
    func grantPanes() {
        // The two panes, spelled exactly as macOS names them.
        #expect(TCCPreferences.filesFoldersPane == "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesFolders")
        #expect(TCCPreferences.fullDiskAccessPane == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")

        #expect(TCCPreferences.pane(for: home + "/Desktop", home: home) == TCCPreferences.filesFoldersPane)
        #expect(TCCPreferences.pane(for: home + "/Downloads/app.dmg", home: home) == TCCPreferences.filesFoldersPane)
        #expect(TCCPreferences.pane(for: home + "/Library/Caches/uv", home: home) == TCCPreferences.filesFoldersPane)

        // Full Disk Access domains.
        #expect(TCCPreferences.pane(for: home + "/Library/Mail", home: home) == TCCPreferences.fullDiskAccessPane)
        #expect(TCCPreferences.pane(for: home + "/Library/Caches/com.apple.Safari", home: home) == TCCPreferences.fullDiskAccessPane)
        #expect(TCCPreferences.pane(for: home + "/Library/Containers/com.docker.docker", home: home) == TCCPreferences.fullDiskAccessPane)
        // The Trash sits in the home and is still not a Files-and-Folders folder.
        #expect(TCCPreferences.pane(for: home + "/.Trash", home: home) == TCCPreferences.fullDiskAccessPane)
        // Anything outside the user's own home is not a Files-and-Folders folder.
        #expect(TCCPreferences.pane(for: "/Library/Caches", home: home) == TCCPreferences.fullDiskAccessPane)
        #expect(TCCPreferences.pane(for: "", home: home) == TCCPreferences.filesFoldersPane)
    }

    @Test("preflight names the state a row should show before anything is measured")
    func preflightStates() throws {
        let box = try TempBox("preflight")
        let folders = ProtectedFolderPolicy(home: box.path)
        #expect(ScanGate.preflight(box.path + "/Desktop", folders: folders) == .off)
        #expect(ScanGate.preflight(box.path + "/Library/Caches", folders: folders) == .ok)

        let denials = ScanDenials()
        denials.record(box.path + "/Library/Caches/App", reason: "du: Permission denied")
        #expect(ScanGate.preflight(box.path + "/Library/Caches/App", denials: denials) == .denied)
        // A switched-off folder outranks a stale refusal: the honest answer is "you did
        // not ask for this one".
        #expect(ScanGate.preflight(box.path + "/Desktop", folders: folders, denials: denials) == .off)
    }
}

// MARK: - First-launch onboarding line

@MainActor
struct OnboardingTests {
    @Test("the first-launch line shows once, then never again")
    func onceEver() throws {
        let suiteName = "pt.trinkes.storagewatch.onboarding.test.\(UUID().uuidString)"
        let suite = try #require(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }

        let firstLaunch = OnboardingStore(defaults: suite)
        #expect(!firstLaunch.hasSeenScanNotice, "no flag yet: the line is shown")
        firstLaunch.markScanNoticeSeen()
        #expect(firstLaunch.hasSeenScanNotice)

        // The next launch reads the same flag, so the line is gone for good.
        #expect(OnboardingStore(defaults: suite).hasSeenScanNotice)
        // A different suite has never seen it.
        #expect(!OnboardingStore.temporary().hasSeenScanNotice)
    }

    @Test("the notice is the spec's sentence")
    func wording() {
        #expect(
            OnboardingStore.scanNotice
                == "StorageWatch scans only known cache paths; personal folders stay off until you enable them."
        )
    }
}
