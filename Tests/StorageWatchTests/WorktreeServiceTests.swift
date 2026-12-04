import Foundation
import Testing
@testable import StorageWatch

/// Classification tests over real throwaway repositories created in
/// `FileManager.temporaryDirectory`. The idle threshold is injected so a freshly
/// created fixture can be exercised as "idle".
struct WorktreeServiceTests {
    private func scanOptions(for root: URL, staleDays: Double) -> WorktreeService.Options {
        WorktreeService.Options(roots: [root.path], staleDays: staleDays, now: Date(), maxDepth: 3)
    }

    private func worktree(_ scan: WorktreeScan, at url: URL) throws -> WorktreeInfo {
        try #require(scan.worktrees.first { $0.path == url.path }, "worktree \(url.path) not discovered")
    }

    // MARK: - Verdicts on real repositories

    @Test("a clean, merged, idle worktree is SAFE")
    func mergedCleanWorktreeIsSafe() async throws {
        let fixture = try GitFixture.create()
        let repo = try fixture.makeRepository("repo-merged")
        let linked = try fixture.addWorktree(in: repo, name: "repo-merged-done", branch: "feature/done")
        // Advance main so the worktree HEAD is a strict ancestor.
        try fixture.commitFile(in: repo, file: "next.md", contents: "next\n", message: "advance main")

        let scan = await WorktreeService.scan(options: scanOptions(for: fixture.root, staleDays: -1))
        let info = try worktree(scan, at: linked)

        #expect(info.merged == .merged)
        #expect(info.dirty == false)
        #expect(info.verdict == .safe)
        #expect(info.sizeBytes >= 0)
        #expect(scan.reclaimableBytes >= info.sizeBytes)
    }

    @Test("a dirty worktree is REVIEW even when merged")
    func dirtyWorktreeIsReview() async throws {
        let fixture = try GitFixture.create()
        let repo = try fixture.makeRepository("repo-dirty")
        let linked = try fixture.addWorktree(in: repo, name: "repo-dirty-wt", branch: "feature/dirty")
        try fixture.commitFile(in: repo, file: "next.md", contents: "next\n", message: "advance main")
        // Untracked file in the worktree makes it dirty.
        try FileManager.default.writeDataToDisk(
            Data("scratch\n".utf8),
            at: linked.appendingPathComponent("scratch.txt")
        )

        let scan = await WorktreeService.scan(options: scanOptions(for: fixture.root, staleDays: -1))
        let info = try worktree(scan, at: linked)

        #expect(info.dirty == true)
        #expect(info.verdict == .review)
        #expect(info.reason.contains("uncommitted"))
    }

    @Test("an unmerged worktree is REVIEW")
    func unmergedWorktreeIsReview() async throws {
        let fixture = try GitFixture.create()
        let repo = try fixture.makeRepository("repo-unmerged")
        let linked = try fixture.addWorktree(in: repo, name: "repo-unmerged-wt", branch: "feature/loose")
        try fixture.commitFile(in: linked, file: "idea.md", contents: "idea\n", message: "unique work")

        let scan = await WorktreeService.scan(options: scanOptions(for: fixture.root, staleDays: -1))
        let info = try worktree(scan, at: linked)

        #expect(info.merged == .unmerged)
        #expect(info.verdict == .review)
        #expect(info.reason.contains("not merged"))
    }

    @Test("a squash-merged worktree is SAFE")
    func squashMergedWorktreeIsSafe() async throws {
        let fixture = try GitFixture.create()
        let repo = try fixture.makeRepository("repo-squash")
        let linked = try fixture.addWorktree(in: repo, name: "repo-squash-wt", branch: "feature/squashed")
        try fixture.commitFile(in: linked, file: "patch.md", contents: "patched\n", message: "the change")
        let sha = try fixture.head(linked)
        // A reworded replay produces a different SHA with an identical patch-id, which is
        // exactly what `git cherry` reports as "-".
        try fixture.squashOnto(repo, sha: sha)
        #expect(try fixture.head(repo) != sha, "the squash must not reproduce the original SHA")

        let scan = await WorktreeService.scan(options: scanOptions(for: fixture.root, staleDays: -1))
        let info = try worktree(scan, at: linked)

        #expect(info.merged == .squashMerged)
        #expect(info.verdict == .safe)
        #expect(info.reason.contains("squash-merged"))
    }

    @Test("the idle gate demotes a merged worktree to REVIEW")
    func idleGateDemotesRecentWorktree() async throws {
        let fixture = try GitFixture.create()
        let repo = try fixture.makeRepository("repo-recent")
        let linked = try fixture.addWorktree(in: repo, name: "repo-recent-wt", branch: "feature/fresh")
        try fixture.commitFile(in: repo, file: "next.md", contents: "next\n", message: "advance main")

        let scan = await WorktreeService.scan(options: scanOptions(for: fixture.root, staleDays: 7))
        let info = try worktree(scan, at: linked)

        #expect(info.merged == .merged)
        #expect(info.verdict == .review)
        #expect(info.reason.contains("active"))
    }

    @Test("a locked worktree is REVIEW")
    func lockedWorktreeIsReview() async throws {
        let fixture = try GitFixture.create()
        let repo = try fixture.makeRepository("repo-locked")
        let linked = try fixture.addWorktree(in: repo, name: "repo-locked-wt", branch: "feature/locked")
        try fixture.commitFile(in: repo, file: "next.md", contents: "next\n", message: "advance main")
        _ = try fixture.git(["worktree", "lock", linked.path], at: repo)

        let scan = await WorktreeService.scan(options: scanOptions(for: fixture.root, staleDays: -1))
        let info = try worktree(scan, at: linked)

        #expect(info.locked == true)
        #expect(info.verdict == .review)
        #expect(info.reason.contains("locked"))
    }

    @Test("the main worktree is KEEP and a prunable one is REVIEW")
    func mainIsKeepAndMissingIsReview() async throws {
        let fixture = try GitFixture.create()
        let repo = try fixture.makeRepository("repo-main")
        let linked = try fixture.addWorktree(in: repo, name: "repo-main-wt", branch: "feature/gone")
        try fixture.commitFile(in: repo, file: "next.md", contents: "next\n", message: "advance main")

        let mainScan = await WorktreeService.scan(options: scanOptions(for: fixture.root, staleDays: -1))
        let main = try worktree(mainScan, at: repo)
        #expect(main.verdict == .keep)
        #expect(main.isMain == true)

        // Delete the directory behind git's back: it becomes prunable.
        try FileManager.default.removeItem(at: linked)
        let prunedScan = await WorktreeService.scan(options: scanOptions(for: fixture.root, staleDays: -1))
        let ghost = try worktree(prunedScan, at: linked)
        #expect(ghost.prunable == true)
        #expect(ghost.verdict == .review)
        #expect(ghost.sizeBytes == 0)
    }

    @Test("removal trashes the directory and prunes the repository record")
    func removalMovesToTrashAndPrunes() async throws {
        let fixture = try GitFixture.create()
        let repo = try fixture.makeRepository("repo-remove")
        let linked = try fixture.addWorktree(in: repo, name: "repo-remove-wt", branch: "feature/remove")
        try fixture.commitFile(in: repo, file: "next.md", contents: "next\n", message: "advance main")

        // Redirect the Trash into the sandbox so the real ~/.Trash is untouched.
        let trash = fixture.home.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)

        let sandboxTrash = fixture.home.appendingPathComponent(".Trash", isDirectory: true)
        let result = await WorktreeService.remove(
            worktree: linked.path,
            in: repo.path,
            trasher: { path in
                let url = URL(fileURLWithPath: path)
                try FileManager.default.moveItem(
                    at: url,
                    to: sandboxTrash.appendingPathComponent(url.lastPathComponent)
                )
            }
        )
        if case .failure(let error) = result { Issue.record("removal failed: \(error)") }
        let stillThere = FileManager.default.fileExists(atPath: linked.path)
        #expect(stillThere == false, "worktree directory should no longer be in place")
        #expect(FileManager.default.fileExists(atPath: sandboxTrash.appendingPathComponent(linked.lastPathComponent).path))

        let listing = try fixture.git(["worktree", "list", "--porcelain"], at: repo)
        #expect(!listing.contains(linked.path))
    }

    // MARK: - Pure classification

    @Test("classify covers every gate")
    func classifyGates() {
        func verdict(
            main: Bool = false,
            dirty: Bool = false,
            merged: MergedState = .merged,
            locked: Bool = false,
            prunable: Bool = false,
            idle: Double = 30,
            stale: Double = 7
        ) -> (WorktreeVerdict, String) {
            WorktreeService.classify(
                .init(
                    isMain: main, dirty: dirty, merged: merged, locked: locked,
                    prunable: prunable, idleDays: idle, staleDays: stale
                )
            )
        }

        #expect(verdict().0 == .safe)
        #expect(verdict(main: true).0 == .keep)
        #expect(verdict(dirty: true).0 == .review)
        #expect(verdict(merged: .unmerged).0 == .review)
        #expect(verdict(merged: .unknown).0 == .review)
        #expect(verdict(locked: true).0 == .review)
        #expect(verdict(prunable: true).0 == .review)
        #expect(verdict(idle: 2, stale: 7).0 == .review)
        #expect(verdict(merged: .squashMerged).0 == .safe)
        #expect(verdict(merged: .squashMerged).1.contains("squash-merged"))
        // Boundary: idle must be strictly greater than the threshold.
        #expect(verdict(idle: 7, stale: 7).0 == .review)
        #expect(verdict(idle: 7.0001, stale: 7).0 == .safe)
    }

    // MARK: - Porcelain parsing

    @Test("parses git worktree list --porcelain")
    func parsesPorcelain() {
        let sample = """
        worktree /repos/main
        HEAD 1111111111111111111111111111111111111111
        branch refs/heads/main

        worktree /repos/linked
        HEAD 2222222222222222222222222222222222222222
        branch refs/heads/feature/x

        worktree /repos/locked-one
        HEAD 3333333333333333333333333333333333333333
        branch refs/heads/locked
        locked for an agent

        worktree /repos/gone
        HEAD 4444444444444444444444444444444444444444
        prunable missing

        worktree /repos/detached
        HEAD 5555555555555555555555555555555555555555
        detached
        """
        let parsed = WorktreeService.parseWorktreeList(sample)
        #expect(parsed.count == 5)
        #expect(parsed[0].path == "/repos/main")
        #expect(parsed[0].branch == "main")
        #expect(parsed[1].branch == "feature/x")
        #expect(parsed[2].locked)
        #expect(parsed[3].prunable)
        #expect(parsed[4].isDetached)
        #expect(parsed[4].branch == "detached HEAD")
        #expect(parsed.allSatisfy { !$0.head.isEmpty })
    }

    @Test("discovery skips node_modules and honours depth")
    func discoveryIgnoresNoise() async throws {
        let fixture = try GitFixture.create(name: "discover-\(UUID().uuidString.prefix(6))")
        _ = try fixture.makeRepository("deep")
        // A repo hidden inside node_modules must not be reported.
        let hidden = fixture.root.appendingPathComponent("node_modules/pkg", isDirectory: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        _ = try fixture.git(["init", "--quiet", "."], at: hidden)

        let found = await WorktreeService.discoverRepositories(roots: [fixture.root.path], maxDepth: 4)
        #expect(found.contains { $0.hasSuffix("/deep") })
        #expect(!found.contains { $0.contains("node_modules") })
    }
}
