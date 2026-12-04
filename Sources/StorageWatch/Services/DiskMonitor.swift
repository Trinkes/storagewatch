import AppKit
import Foundation

/// Reads volume statistics and counts local Time Machine snapshots.
enum DiskMonitor {
    /// The volume the app watches by default: the writable data volume.
    static let defaultMount = "/System/Volumes/Data"

    static func stats(mount: String = defaultMount) -> DiskStats {
        // Fake mode performs no disk reads at all, including statfs/resourceValues.
        if AppEnvironment.isFake {
            var fake = Fake.disk
            fake.mountPoint = mount
            return fake
        }
        let url = URL(fileURLWithPath: mount, isDirectory: true)
        let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeNameKey,
        ])

        var total = Int64(values?.volumeTotalCapacity ?? 0)
        var available = Int64(values?.volumeAvailableCapacity ?? 0)
        let important = Int64(values?.volumeAvailableCapacityForImportantUsage ?? 0)
        let name = values?.volumeName ?? (mount as NSString).lastPathComponent

        // statfs is the source of truth when resourceValues is unavailable.
        var fs = statfs()
        if statfs(mount, &fs) == 0, fs.f_blocks > 0 {
            let blockSize = Int64(fs.f_bsize)
            if total == 0 { total = Int64(fs.f_blocks) * blockSize }
            if available == 0 { available = Int64(fs.f_bavail) * blockSize }
        }

        let purgeable = max(0, important - available)

        return DiskStats(
            totalBytes: total,
            freeBytes: available,
            purgeableBytes: purgeable,
            volumeName: name,
            mountPoint: mount,
            snapshotCount: 0
        )
    }

    /// Local Time Machine snapshots on the data volume. Info-only: the app never
    /// deletes them (they are purged by the system under pressure).
    static func localSnapshots(mount: String = "/") async -> [String] {
        guard !AppEnvironment.isFake else { return Fake.localSnapshots }
        guard Tool.isAvailable("tmutil") else { return [] }
        let result = await Shell.tool("tmutil", ["listlocalsnapshots", mount], timeout: Shell.shortTimeout)
        guard result.didSucceed else { return [] }
        return result.stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("com.apple.TimeMachine") }
    }

    /// Re-runs `stats` with the snapshot count filled in.
    static func statsWithSnapshots(mount: String = defaultMount) async -> DiskStats {
        var stats = stats(mount: mount)
        stats.snapshotCount = await localSnapshots(mount: "/").count
        return stats
    }
}

/// A deletion operation. Production code always uses `Trash.move`; tests inject a
/// sandbox-local implementation so nothing lands in the user's real Trash.
typealias TrashOperation = @Sendable (String) throws -> Void

/// Central gateway for every deletion the app performs. Always uses the Trash.
enum Trash {
    /// The user's Trash folder. StorageWatch measures it and opens it — it never empties it.
    static var path: String { FSPath.expand("~/.Trash") }

    enum TrashError: LocalizedError {
        case missing(String)
        case failed(String, String)

        var errorDescription: String? {
            switch self {
            case .missing(let path): "Nothing to remove at \(path)"
            case .failed(let path, let message): "Could not trash \(path): \(message)"
            }
        }
    }

    /// Move `path` to the Trash via `FileManager.trashItem`.
    /// Returns the resulting URL inside ~/.Trash when available.
    @discardableResult
    static func move(_ path: String) throws -> URL? {
        guard !path.isEmpty else { throw TrashError.missing(path) }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { throw TrashError.missing(path) }
        var resulting: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
            return resulting as URL?
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            throw TrashError.missing(path)
        } catch {
            throw TrashError.failed(path, error.localizedDescription)
        }
    }

    /// Best-effort move that reports failures as values instead of throwing.
    static func attempt(_ path: String) -> Result<URL?, Error> {
        do { return .success(try move(path)) } catch { return .failure(error) }
    }

    /// Opens the Trash in Finder. Used by the Trash catalog entry — the app never
    /// empties it.
    @MainActor
    static func openInFinder() {
        let trash = URL(fileURLWithPath: Self.path, isDirectory: true)
        if !NSWorkspace.shared.open(trash) {
            NSWorkspace.shared.activateFileViewerSelecting([trash])
        }
    }
}
