import Foundation
import Testing
@testable import StorageWatch

/// The Clean header's Trash line: the entry→row mapping behind `TRASH ······ 4.2 GB · Open`,
/// including the two states that must never print a fabricated size — a refusal and an empty
/// Trash. No file is read and nothing is deleted: the row only ever offers to open the Trash.
struct TrashRowTests {
    private let gb: Int64 = 1_000_000_000
    private let mb: Int64 = 1_000_000
    /// A Trash inside the current home, which is what the Grant routing is judged against.
    private let trashPath = FSPath.expand("~/.Trash")

    private func entry(
        bytes: Int64,
        access: AccessState = .ok,
        exists: Bool = true,
        path: String? = nil
    ) -> CacheEntry {
        let path = path ?? trashPath
        return CacheEntry(
            id: "trash",
            name: "Trash",
            path: path,
            paths: [path],
            bytes: bytes,
            safety: .review,
            lastModified: nil,
            cleanerKind: .trashFolder,
            cleanCommand: nil,
            requiresDaemon: false,
            exists: exists,
            note: "StorageWatch only opens the Trash — it never empties it.",
            access: access
        )
    }

    // MARK: - Size present

    @Test("a measured Trash prints its size and one Open action")
    func measured() {
        let row = TrashRow.from(entry: entry(bytes: 4_200_000_000))
        #expect(row.state == .measured(4_200_000_000))
        #expect(row.sizeText == "4.2 GB")
        #expect(row.showsOpen)
        #expect(row.action == .open)
        #expect(row.line == "TRASH ······ 4.2 GB · Open")
        #expect(row.hint == nil)
        // The row carries no delete affordance of any kind.
        #expect(row.action != .grant)
    }

    @Test("the Trash size comes from the same scan as the cache rows")
    func fakeDatasetRow() throws {
        // Fake mode is what `--screenshot clean` renders, so the published frame carries a
        // 1.8 GB Trash line.
        let caches = Fake.caches(now: Date())
        let found = caches.first(where: \.isTrash)
        let trash = try #require(found)
        #expect(trash.bytes == 1_800 * mb)
        #expect(trash.access == .ok)
        let row = TrashRow.from(entry: trash)
        #expect(row.sizeText == "1.8 GB")
        #expect(row.line == "TRASH ······ 1.8 GB · Open")
    }

    // MARK: - Denied

    @Test("a refusal says no access and offers Grant, never a size")
    func denied() {
        let row = TrashRow.from(entry: entry(bytes: 0, access: .denied))
        #expect(row.state == .denied)
        #expect(row.sizeText == "no access")
        #expect(row.line == "TRASH ······ no access · Grant…")
        #expect(!row.showsOpen)
        #expect(row.action == .grant)
        // TCC-FRIENDLY: the refusal names the pane that can change the answer, routed by
        // the path — ~/.Trash is not a Files-and-Folders folder, so it points at Full Disk
        // Access, which is the only pane that can read it.
        #expect(row.hint == AccessState.fullDiskHint)
        #expect(TCCPreferences.pane(for: row.path) == TCCPreferences.fullDiskAccessPane)
        #expect(row.path == trashPath)
    }

    @Test("an entry that was never allowed to be read is not called empty")
    func blockedReads() {
        #expect(TrashRow.from(entry: entry(bytes: 0, access: .off)).state == .denied)
        // A Trash folder that does not exist has nothing in it — that is `empty`, not a
        // refusal, and it prints no size.
        #expect(TrashRow.from(entry: entry(bytes: 0, exists: false)).state == .empty)
    }

    // MARK: - Empty

    @Test("an empty Trash prints empty with no Open button")
    func empty() {
        for bytes: Int64 in [0, -1] {
            let row = TrashRow.from(entry: entry(bytes: bytes))
            #expect(row.state == .empty)
            #expect(row.sizeText == "empty")
            #expect(row.line == "TRASH ······ empty")
            #expect(!row.showsOpen)
            #expect(row.action == .none)
            #expect(row.hint == nil)
        }
        // No scan result at all reads the same way: nothing to open, nothing invented.
        #expect(TrashRow.from(entry: nil) == TrashRow(state: .empty))
    }

    @Test("one byte in the Trash is enough to offer Open")
    func almostEmpty() {
        let row = TrashRow.from(entry: entry(bytes: 1))
        #expect(row.state == .measured(1))
        #expect(row.sizeText == "1 B")
        #expect(row.showsOpen)
    }

    // MARK: - Wiring

    @Test("the catalog's Trash entry is the one the row reads")
    func catalogEntry() throws {
        let definition = try #require(CacheCatalog.definitions.first(where: { $0.id == "trash" }))
        #expect(definition.kind == .trashFolder)
        #expect(definition.paths == ["~/.Trash"])
        #expect(Trash.path.hasSuffix("/.Trash"))
    }
}
