import Foundation

/// Result of a subprocess run. Never throws — failures are reported as data so
/// that a broken tool (e.g. an unreachable Docker daemon) degrades gracefully.
struct ShellResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool
    let launchError: String?

    var didSucceed: Bool { launchError == nil && !timedOut && exitCode == 0 }
    var failedToLaunch: Bool { launchError != nil }
    var trimmedOutput: String { stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedError: String { stderr.trimmingCharacters(in: .whitespacesAndNewlines) }

    static let unavailable = ShellResult(
        exitCode: -1, stdout: "", stderr: "tool unavailable", timedOut: false, launchError: "tool unavailable"
    )
}

/// Process runner with a mandatory timeout on every invocation.
///
/// Timeouts are per-call: `Shell.shortTimeout` (5 s) is the default and is used for
/// every informational probe (git, brew, docker, tmutil). Long-running work uses an
/// explicit larger budget — see `Shell.duTimeout` / `Shell.cleanTimeout`.
enum Shell {
    /// Every informational probe (git, brew, docker, tmutil) is bounded by this.
    static let shortTimeout: TimeInterval = 5
    /// `du` needs a larger budget: measuring ~/Library/Caches takes ~14 s on this machine.
    static let duTimeout: TimeInterval = 120
    /// Maintainer cleanup commands (`brew cleanup -s`, `uv cache clean`).
    static let cleanTimeout: TimeInterval = 300
    /// How often a streaming run polls the output files (the live Reclaim panel tails them).
    static let streamPollInterval: TimeInterval = 0.12

    /// Temporary stdout/stderr files for one subprocess, cleaned up when the run ends.
    private final class IOscratch {
        enum Stream { case stdout, stderr }

        private let fm = FileManager.default
        private var directory: URL?
        private var handles: [Stream: FileHandle] = [:]
        private var readers: [Stream: FileHandle] = [:]

        func prepare() -> Bool {
            let base = fm.temporaryDirectory
                .appendingPathComponent("storagewatch-\(UUID().uuidString)", isDirectory: true)
            do {
                try fm.createDirectory(at: base, withIntermediateDirectories: true)
            } catch {
                return false
            }
            directory = base
            for stream in [Stream.stdout, .stderr] {
                let url = base.appendingPathComponent(stream == .stdout ? "stdout" : "stderr")
                fm.createFile(atPath: url.path, contents: nil)
                guard let handle = try? FileHandle(forWritingTo: url) else { return false }
                handles[stream] = handle
            }
            return true
        }

        func writeHandle(for stream: Stream) -> FileHandle { handles[stream] ?? .nullDevice }

        /// Everything appended to stdout and stderr since the last `drain`.
        /// Separate read handles keep their own offsets, so the final `read` still
        /// returns the whole capture.
        func drain() -> String {
            var text = ""
            for stream in [Stream.stdout, .stderr] {
                guard let directory else { continue }
                let url = directory.appendingPathComponent(stream == .stdout ? "stdout" : "stderr")
                if readers[stream] == nil, let handle = try? FileHandle(forReadingFrom: url) {
                    readers[stream] = handle
                }
                guard let handle = readers[stream], let data = try? handle.readToEnd(), !data.isEmpty else { continue }
                text += String(decoding: data, as: UTF8.self)
            }
            return text
        }

        func finish() {
            for handle in handles.values { try? handle.close() }
            handles.removeAll()
            for handle in readers.values { try? handle.close() }
            readers.removeAll()
        }

        func read(_ stream: Stream) -> String {
            guard let directory else { return "" }
            let url = directory.appendingPathComponent(stream == .stdout ? "stdout" : "stderr")
            guard let data = try? Data(contentsOf: url) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }

        deinit {
            if let directory { try? fm.removeItem(at: directory) }
        }
    }

    /// Run `launchPath` with `args`, blocking the calling (non-cooperative) thread.
    /// Always returns; a timeout kills the child process.
    /// - Parameter onOutput: called with each complete stdout/stderr line while the child
    ///   runs, so the live Reclaim panel can stream output. When nil the child is simply
    ///   waited on, exactly as before.
    @discardableResult
    static func run(
        _ launchPath: String,
        _ args: [String],
        timeout: TimeInterval = shortTimeout,
        cwd: String? = nil,
        extraEnv: [String: String] = [:],
        onOutput: ((String) -> Void)? = nil
    ) -> ShellResult {
        guard FileManager.default.isExecutableFile(atPath: launchPath) else {
            return ShellResult(
                exitCode: -1, stdout: "", stderr: "not executable: \(launchPath)",
                timedOut: false, launchError: "not executable: \(launchPath)"
            )
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = args
        if let cwd { proc.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Tool.searchPathString
        for (key, value) in extraEnv { env[key] = value }
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice

        // Output is captured to temporary files rather than pipes. Pipes need either a
        // blocked thread per stream (which starves under a fan-out scan) or a
        // readability handler (which races with a fast-exiting child and can lose data);
        // files are race-free and are not limited to the 64 KB pipe buffer.
        let scratch = IOscratch()
        guard scratch.prepare() else {
            return ShellResult(
                exitCode: -1, stdout: "", stderr: "could not create scratch space",
                timedOut: false, launchError: "could not create scratch space"
            )
        }
        proc.standardOutput = scratch.writeHandle(for: .stdout)
        proc.standardError = scratch.writeHandle(for: .stderr)

        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }

        do {
            try proc.run()
        } catch {
            proc.terminationHandler = nil
            scratch.finish()
            return ShellResult(
                exitCode: -1, stdout: "", stderr: error.localizedDescription,
                timedOut: false, launchError: error.localizedDescription
            )
        }

        var timedOut = false
        var feeder = onOutput.map { LineFeeder(onLine: $0) }
        let budget = DispatchTime.now() + .milliseconds(Int(timeout * 1_000) + 50)
        if feeder != nil {
            // Streaming: wait in short slices, forwarding whole lines as they land.
            while true {
                if exited.wait(timeout: .now() + .milliseconds(Int(Self.streamPollInterval * 1_000))) == .timedOut {
                    feeder?.feed(scratch.drain())
                    if DispatchTime.now() >= budget { timedOut = true; break }
                    continue
                }
                break
            }
        } else if exited.wait(timeout: budget) == .timedOut {
            timedOut = true
        }
        feeder?.feed(scratch.drain())
        feeder?.flush()

        if timedOut {
            // Escalate quickly: SIGINT, SIGTERM, then SIGKILL. Every step is bounded so a
            // wedged child (e.g. docker against a dead daemon) can never stall a scan.
            proc.interrupt()
            if exited.wait(timeout: .now() + .milliseconds(400)) == .timedOut {
                proc.terminate()
                if exited.wait(timeout: .now() + .milliseconds(400)) == .timedOut {
                    kill(proc.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + .seconds(2))
                }
            }
        }
        let exitCode: Int32 = proc.isRunning ? -1 : proc.terminationStatus
        scratch.finish()

        return ShellResult(
            exitCode: exitCode,
            stdout: scratch.read(.stdout),
            stderr: scratch.read(.stderr),
            timedOut: timedOut,
            launchError: nil
        )
    }

    /// Convenience: run a resolved tool by bare name (`"git"`, `"brew"`).
    static func tool(
        _ name: String,
        _ args: [String],
        timeout: TimeInterval = shortTimeout,
        cwd: String? = nil,
        extraEnv: [String: String] = [:]
    ) async -> ShellResult {
        guard let path = Tool.resolve(name) else { return .unavailable }
        return await Blocking.value { run(path, args, timeout: timeout, cwd: cwd, extraEnv: extraEnv) }
    }
}

/// Splits a growing capture into whole lines for the live output panel.
///
/// Used from a single blocking thread, so the partial-line buffer needs no locking.
struct LineFeeder {
    private var partial = ""
    private let onLine: (String) -> Void

    init(onLine: @escaping (String) -> Void) { self.onLine = onLine }

    mutating func feed(_ text: String) {
        guard !text.isEmpty else { return }
        partial += text
        while let index = partial.firstIndex(where: { $0.isNewline }) {
            let line = String(partial[partial.startIndex..<index]).trimmingCharacters(in: .whitespaces)
            partial = String(partial[partial.index(after: index)...])
            if !line.isEmpty { onLine(line) }
        }
    }

    /// Emits whatever is left when the child exits without a trailing newline.
    mutating func flush() {
        let line = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        partial = ""
        if !line.isEmpty { onLine(line) }
    }
}

/// Locates command-line tools. GUI apps launched from Finder inherit a minimal PATH,
/// so we search the usual Homebrew / user directories explicitly.
enum Tool {
    private static let extraDirs: [String] = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "\(FSPath.home)/.local/bin",
        "/usr/local/go/bin",
        "\(FSPath.home)/.cargo/bin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin",
    ]

    static var searchDirs: [String] {
        let fromEnv = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return (fromEnv + extraDirs).filter { !$0.isEmpty }
    }

    static var searchPathString: String {
        searchDirs.joined(separator: ":")
    }

    private static let cache = PathCache()

    /// Absolute path of an executable, or nil when it is not installed.
    static func resolve(_ name: String) -> String? {
        if let hit = cache.get(name) { return hit }
        if name.contains("/") {
            let expanded = FSPath.expand(name)
            let found = FileManager.default.isExecutableFile(atPath: expanded) ? expanded : nil
            cache.set(name, found)
            return found
        }
        var result: String?
        for dir in searchDirs {
            let candidate = dir + "/" + name
            if FileManager.default.isExecutableFile(atPath: candidate) {
                result = candidate
                break
            }
        }
        cache.set(name, result)
        return result
    }

    static func isAvailable(_ name: String) -> Bool { resolve(name) != nil }

    /// Memoised lookups. A lock (not an actor) because `resolve` is called from
    /// synchronous code paths such as `Shell.run`.
    private final class PathCache: @unchecked Sendable {
        private var store: [String: String?] = [:]
        private let lock = NSLock()

        func get(_ key: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return store[key] ?? nil
        }

        func set(_ key: String, _ value: String?) {
            lock.lock()
            defer { lock.unlock() }
            store[key] = value
        }
    }
}

/// Bridges blocking work (subprocesses, `du`) onto a dedicated queue so the
/// cooperative concurrency pool is never blocked.
enum Blocking {
    static let queue = DispatchQueue(
        label: "pt.trinkes.storagewatch.blocking",
        qos: .utility,
        attributes: .concurrent,
        autoreleaseFrequency: .workItem
    )

    static func value<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }
}

/// Bounded fan-out over an async body (used for parallel `du -sk` calls).
enum Parallel {
    actor Limiter {
        private var available: Int
        private var waiters: [CheckedContinuation<Void, Never>] = []
        init(_ count: Int) { available = max(1, count) }
        func acquire() async {
            if available > 0 { available -= 1; return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func release() {
            if waiters.isEmpty { available += 1 } else { waiters.removeFirst().resume() }
        }
    }

    static func map<T: Sendable, R: Sendable>(
        _ items: [T],
        limit: Int,
        _ body: @escaping @Sendable (T) async -> R
    ) async -> [R] {
        guard !items.isEmpty else { return [] }
        let limiter = Limiter(limit)
        let pairs = await withTaskGroup(of: (Int, R).self) { group -> [(Int, R)] in
            for (index, item) in items.enumerated() {
                group.addTask {
                    await limiter.acquire()
                    let result = await body(item)
                    await limiter.release()
                    return (index, result)
                }
            }
            var collected: [(Int, R)] = []
            collected.reserveCapacity(items.count)
            for await pair in group { collected.append(pair) }
            return collected
        }
        // Preserve input order so callers get deterministic output.
        return pairs.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
