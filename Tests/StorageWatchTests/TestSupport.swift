import Foundation
@testable import StorageWatch

/// Scratch directory that is removed when the box is deallocated.
final class TempBox: @unchecked Sendable {
    let url: URL
    private let fm = FileManager.default

    init(_ name: String = "storagewatch") throws {
        url = fm.temporaryDirectory
            .appendingPathComponent("sw-\(name)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

    var path: String { url.path }

    @discardableResult
    func subdirectory(_ relative: String) throws -> URL {
        let target = url.appendingPathComponent(relative, isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    func writeFile(_ relative: String, bytes: Int) throws -> URL {
        let target = url.appendingPathComponent(relative)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: target)
        return target
    }

    func removeAll() {
        try? fm.removeItem(at: url)
    }

    deinit {
        try? fm.removeItem(at: url)
    }
}

/// Builds throwaway git repositories inside a sandbox whose `HOME` points at a temp
/// directory, so no global gitconfig, hooks or credentials are read.
struct GitFixture: Sendable {
    let root: URL
    let home: URL

    static let gitBinary: String = Tool.resolve("git") ?? "/usr/bin/git"

    static func create(name: String = "git-\(UUID().uuidString.prefix(8))") throws -> GitFixture {
        let fm = FileManager.default
        // `git worktree list` reports canonical paths (/var is a symlink to /private/var),
        // so the fixture root must be canonicalised or nothing would ever match.
        // `resolvingSymlinksInPath()` strips /private again, hence realpath(3).
        let base = URL(fileURLWithPath: FSPath.canonical(fm.temporaryDirectory.path))
            .appendingPathComponent(name, isDirectory: true)
        let root = base.appendingPathComponent("roots", isDirectory: true)
        let home = base.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        return GitFixture(root: root, home: home)
    }

    var environment: [String: String] {
        ["HOME": home.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"]
    }

    @discardableResult
    func git(_ arguments: [String], at path: URL) throws -> String {
        let base = [
            "-c", "user.name=StorageWatch Test",
            "-c", "user.email=swtest@example.invalid",
            "-c", "init.defaultBranch=main",
            "-c", "commit.gpgsign=false",
            "-c", "core.autocrlf=false",
        ]
        let result = Shell.run(
            GitFixture.gitBinary,
            base + arguments,
            timeout: 30,
            cwd: path.path,
            extraEnv: environment
        )
        guard result.didSucceed else {
            throw GitError.failed(arguments.joined(separator: " "), result.trimmedError)
        }
        return result.trimmedOutput
    }

    enum GitError: Error, CustomStringConvertible {
        case failed(String, String)

        var description: String {
            switch self {
            case .failed(let command, let error): "git \(command) failed: \(error)"
            }
        }
    }

    /// A repository with one commit on `main`.
    func makeRepository(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        _ = try git(["init", "--quiet", "."], at: url)
        try FileManager.default.writeDataToDisk(Data("seed\n".utf8), at: url.appendingPathComponent("README.md"))
        _ = try git(["add", "-A"], at: url)
        _ = try git(["commit", "--quiet", "-m", "initial"], at: url)
        return url
    }

    /// `git worktree add <name> -b <branch>` inside the repository.
    func addWorktree(in repo: URL, name: String, branch: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        _ = try git(["worktree", "add", url.path, "-b", branch], at: repo)
        return url
    }

    func commitFile(in repo: URL, file: String, contents: String, message: String) throws {
        try FileManager.default.writeDataToDisk(Data(contents.utf8), at: repo.appendingPathComponent(file))
        _ = try git(["add", "-A"], at: repo)
        _ = try git(["commit", "--quiet", "-m", message], at: repo)
    }

    func head(_ repo: URL) throws -> String {
        try git(["rev-parse", "HEAD"], at: repo)
    }

    /// Replays `sha` onto the current branch of `repo` so the resulting commit has the
    /// same patch-id but a different SHA — i.e. a real squash-merge.
    func squashOnto(_ repo: URL, sha: String) throws {
        _ = try git(["cherry-pick", "--quiet", sha], at: repo)
        // Cherry-picking an identical commit can reproduce the same SHA (same tree,
        // parents and metadata), which would read as a plain merge. Reword it.
        _ = try git(["commit", "--amend", "--quiet", "-m", "squash: \(sha.prefix(8))"], at: repo)
    }
}

extension FileManager {
    func writeDataToDisk(_ data: Data, at url: URL) throws {
        try createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
}
