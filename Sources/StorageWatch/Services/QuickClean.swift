import Foundation

/// Builds the single "one screen" reclaim list: every `safe` cache, every SAFE
/// worktree, and dangling Docker images.
enum QuickClean {
    static func build(
        caches: [CacheEntry],
        worktrees: [WorktreeInfo],
        localSnapshots: [String],
        preferTrashOverCommands: Bool = false
    ) -> QuickCleanReport {
        var items: [QuickCleanItem] = []

        for cache in caches where cache.safety == .safe && cache.reclaimableBytes > 0 {
            switch cache.cleanerKind {
            case .trashFolder:
                continue
            case .dockerPrune:
                items.append(
                    QuickCleanItem(
                        id: "quick:docker",
                        kind: .docker,
                        name: cache.name,
                        path: nil,
                        paths: [],
                        bytes: cache.reclaimableBytes,
                        detail: cache.note ?? "Docker dangling images",
                        command: cache.cleanCommand,
                        requiresDaemon: true
                    )
                )
            case .command:
                let useCommand = cache.cleanCommand != nil && !preferTrashOverCommands
                items.append(
                    QuickCleanItem(
                        id: "quick:cache:\(cache.id)",
                        kind: .cache,
                        name: cache.name,
                        path: cache.path,
                        paths: cache.paths.filter { FSPath.exists($0) },
                        bytes: cache.reclaimableBytes,
                        detail: useCommand
                            ? (cache.cleanCommand?.joined(separator: " ") ?? "")
                            : "Move to Trash: \(cache.path)",
                        command: useCommand ? cache.cleanCommand : nil,
                        requiresDaemon: cache.requiresDaemon
                    )
                )
            case .trashPaths:
                items.append(
                    QuickCleanItem(
                        id: "quick:cache:\(cache.id)",
                        kind: .cache,
                        name: cache.name,
                        path: cache.path,
                        paths: cache.paths.filter { FSPath.exists($0) },
                        bytes: cache.reclaimableBytes,
                        detail: "Move to Trash: \(cache.paths.filter { FSPath.exists($0) }.joined(separator: ", "))",
                        command: nil,
                        requiresDaemon: cache.requiresDaemon
                    )
                )
            }
        }

        for worktree in worktrees where worktree.verdict == .safe {
            items.append(
                QuickCleanItem(
                    id: "quick:worktree:\(worktree.path)",
                    kind: .worktree,
                    name: "\((worktree.path as NSString).lastPathComponent) — \(worktree.branch)",
                    path: worktree.path,
                    paths: [worktree.path],
                    bytes: worktree.sizeBytes,
                    detail: "\(worktree.merged.label), idle \(String(format: "%.0f", worktree.idleDays)) d",
                    command: nil,
                    repo: worktree.repo
                )
            )
        }

        items.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.name < rhs.name
        }

        return QuickCleanReport(
            items: items,
            totalBytes: items.reduce(Int64(0)) { $0 + $1.bytes },
            localSnapshotCount: localSnapshots.count,
            localSnapshots: localSnapshots,
            dockerAvailable: caches.first(where: { $0.id == "docker-dangling" })?.cleanCommand != nil
        )
    }
}

/// Outcome of a reclaim run.
struct ReclaimOutcome: Sendable {
    var removals: [HistoryRemoval]
    var bytesClaimed: Int64
    var freeBefore: Int64?
    var freeAfter: Int64?
    var bytesMeasured: Int64?

    var succeeded: Int { removals.filter(\.ok).count }
    var failed: Int { removals.filter { !$0.ok }.count }

    /// Prefer the measured df delta when it is plausible, else the sum of item sizes.
    var bestEffortBytes: Int64 {
        if let measured = bytesMeasured, measured > 0 { return measured }
        return bytesClaimed
    }
}

/// Performs reclaim actions. Every filesystem deletion goes through `Trash`
/// (i.e. `FileManager.trashItem`); the app never calls `rm`.
///
/// Maintainer commands (`uv cache clean`, `brew cleanup -s`, …) are the one exception:
/// they are the tools' own supported cleanup path, they delete permanently rather than
/// via the Trash, and they are only used when `preferTrashOverCommands` is off.
///
/// `perform(_:emitting:)` is the single per-item unit of work. `execute` runs a whole
/// batch (the CLI and the single-item actions), and the live Reclaim panel drives the
/// very same step one item at a time so it can report status and stream output.
enum ReclaimEngine {
    static func execute(
        items: [QuickCleanItem],
        history: HistoryStore,
        diskMount: String = DiskMonitor.defaultMount
    ) async -> ReclaimOutcome {
        let freeBefore = DiskMonitor.stats(mount: diskMount).freeBytes

        var removals: [HistoryRemoval] = []
        for item in items {
            removals.append(await perform(item))
        }

        return await finalize(
            removals: removals,
            items: items,
            freeBefore: freeBefore,
            history: history,
            diskMount: diskMount
        )
    }

    /// Closes a batch: waits for the filesystem to settle, measures the free-space delta
    /// and appends one history run.
    static func finalize(
        removals: [HistoryRemoval],
        items: [QuickCleanItem],
        freeBefore: Int64?,
        history: HistoryStore,
        diskMount: String = DiskMonitor.defaultMount,
        measureDelta: Bool = true
    ) async -> ReclaimOutcome {
        var claimed: Int64 = 0
        for (index, removal) in removals.enumerated() where removal.ok {
            claimed += index < items.count ? items[index].bytes : removal.bytes
        }

        var freeAfter: Int64?
        var measured: Int64?
        if measureDelta, let freeBefore {
            // Give the filesystem a moment to settle before measuring the delta.
            try? await Task.sleep(for: .milliseconds(400))
            let after = DiskMonitor.stats(mount: diskMount).freeBytes
            freeAfter = after
            measured = max(0, after - freeBefore)
        }

        let outcome = ReclaimOutcome(
            removals: removals,
            bytesClaimed: claimed,
            freeBefore: freeBefore,
            freeAfter: freeAfter,
            bytesMeasured: measured
        )

        _ = await history.append(
            items: removals,
            bytesClaimed: claimed,
            bytesMeasured: measured,
            freeBefore: freeBefore,
            freeAfter: freeAfter
        )
        return outcome
    }

    /// Runs one item's clean step, forwarding command output line by line.
    static func perform(_ item: QuickCleanItem, emitting emit: ReclaimOutput? = nil) async -> HistoryRemoval {
        switch item.kind {
        case .docker:
            guard let command = item.command, !command.isEmpty else {
                return HistoryRemoval(id: item.id, name: item.name, path: nil, bytes: 0, method: "docker prune", ok: false, error: "docker CLI not found")
            }
            let result = await run(command, timeout: 60, emitting: emit)
            if result.timedOut {
                return HistoryRemoval(id: item.id, name: item.name, path: nil, bytes: 0, method: "docker prune", ok: false, error: "Docker daemon timed out")
            }
            guard result.didSucceed else {
                return HistoryRemoval(id: item.id, name: item.name, path: nil, bytes: 0, method: "docker prune", ok: false, error: result.trimmedError)
            }
            return HistoryRemoval(id: item.id, name: item.name, path: nil, bytes: item.bytes, method: "docker prune", ok: true, error: nil)

        case .worktree:
            guard let path = item.path, let repo = item.repo else {
                return HistoryRemoval(id: item.id, name: item.name, path: item.path, bytes: 0, method: "worktree trash+prune", ok: false, error: "missing path or repository")
            }
            emit?("Move to Trash: \(path)")
            emit?("git -C \(repo) worktree prune")
            let result = await WorktreeService.remove(worktree: path, in: repo)
            switch result {
            case .success(let bytes):
                return HistoryRemoval(id: item.id, name: item.name, path: path, bytes: bytes, method: "trashed, then git worktree prune", ok: true, error: nil)
            case .failure(let error):
                return HistoryRemoval(id: item.id, name: item.name, path: path, bytes: 0, method: "worktree trash+prune", ok: false, error: error.localizedDescription)
            }

        case .cache:
            if let command = item.command, !command.isEmpty {
                let result = await run(command, timeout: Shell.cleanTimeout, emitting: emit)
                if result.didSucceed {
                    return HistoryRemoval(id: item.id, name: item.name, path: item.path, bytes: item.bytes, method: command.joined(separator: " "), ok: true, error: nil)
                }
                let message = result.timedOut ? "command timed out" : (result.trimmedError.isEmpty ? "exit \(result.exitCode)" : result.trimmedError)
                // Fall back to the Trash so the user still gets their space back.
                let trashed = await trashPaths(item.paths, emitting: emit)
                if trashed.0 > 0 {
                    return HistoryRemoval(id: item.id, name: item.name, path: item.path, bytes: trashed.1, method: "moved to Trash (command failed: \(message))", ok: true, error: nil)
                }
                return HistoryRemoval(id: item.id, name: item.name, path: item.path, bytes: 0, method: command.joined(separator: " "), ok: false, error: message)
            }
            let trashed = await trashPaths(item.paths, emitting: emit)
            if trashed.0 == 0 {
                return HistoryRemoval(id: item.id, name: item.name, path: item.path, bytes: 0, method: "move to Trash", ok: false, error: "no existing paths to trash")
            }
            return HistoryRemoval(id: item.id, name: item.name, path: item.path, bytes: trashed.1, method: "moved to Trash", ok: true, error: nil)
        }
    }

    /// Runs a maintainer command, echoing it first and streaming its output.
    private static func run(_ command: [String], timeout: TimeInterval, emitting emit: ReclaimOutput?) async -> ShellResult {
        emit?("$ \(command.joined(separator: " "))")
        return await Blocking.value {
            Shell.run(command[0], Array(command.dropFirst()), timeout: timeout) { line in
                emit?(line)
            }
        }
    }

    /// Trashes each existing path. Returns (count, bytes).
    private static func trashPaths(_ paths: [String], emitting emit: ReclaimOutput? = nil) async -> (Int, Int64) {
        var count = 0
        var bytes: Int64 = 0
        for path in paths {
            guard FSPath.exists(path) else { continue }
            emit?("Move to Trash: \(path)")
            let size = await Blocking.value { SizeMeasurer.bytes(of: path) }
            do {
                try Trash.move(path)
                count += 1
                bytes += size
            } catch {
                // Keep going: one locked cache must not abort the whole batch.
                continue
            }
        }
        return (count, bytes)
    }
}
