import Foundation

// MARK: - The Clean header's Trash line
//
// `TRASH ······ 4.2 GB · Open`. The Trash is the one place the app sends bytes to and
// never takes them out of again, so the Clean page says how much is sitting there and
// offers exactly one action: open it in Finder. There is no delete control on this row,
// or anywhere else in the app.
//
// The size comes from the ordinary cache scan — `~/.Trash` is a catalog entry measured
// through `ScanGate`, which means a refusal is remembered for the session and the app
// never asks macOS twice for the same folder (no prompt storm). This file is the pure
// entry→row mapping the view draws, so the three states are testable without a window.

struct TrashRow: Sendable, Equatable {
    /// What the scan came back with for the Trash folder.
    enum State: Sendable, Equatable {
        /// Bytes in the Trash, measured.
        case measured(Int64)
        /// macOS refused the read — the row says `no access`, never a bogus `0 B`.
        case denied
        /// Nothing in it, or nothing to read.
        case empty
    }

    /// The one action the row offers. `none` is a real answer: an empty Trash has nothing
    /// to open and nothing to grant.
    enum Action: Sendable, Equatable {
        case open
        case grant
        case none
    }

    let state: State
    /// The Trash folder itself, for the Grant routing and the row's help text.
    let path: String

    init(state: State, path: String = Trash.path) {
        self.state = state
        self.path = path
    }

    /// Builds the row from the Trash entry of a cache scan.
    ///
    /// No entry at all (no scan yet, or a catalog without a Trash row) prints `empty`
    /// rather than inventing a size — the same answer a 0-byte Trash gets.
    static func from(entry: CacheEntry?) -> TrashRow {
        guard let entry else { return TrashRow(state: .empty) }
        switch entry.access {
        case .denied:
            return TrashRow(state: .denied, path: entry.path)
        case .off:
            // ~/.Trash is never a protected personal folder, so this cannot happen today.
            // If the policy ever changes, an unreadable Trash says `no access` rather than
            // pretending it is empty.
            return TrashRow(state: .denied, path: entry.path)
        case .ok:
            guard entry.exists, entry.bytes > 0 else { return TrashRow(state: .empty, path: entry.path) }
            return TrashRow(state: .measured(entry.bytes), path: entry.path)
        }
    }

    /// The figure column.
    var sizeText: String {
        switch state {
        case .measured(let bytes): ByteFormat.string(bytes)
        case .denied: "no access"
        case .empty: "empty"
        }
    }

    var action: Action {
        switch state {
        case .measured: .open
        case .denied: .grant
        case .empty: .none
        }
    }

    /// True when the row carries the `Open` button.
    var showsOpen: Bool { action == .open }

    /// The small-caps label the ledger prints on the left.
    static let label = "TRASH"

    /// The line as it reads, with the dot leader collapsed to a fixed run — what the row's
    /// accessibility label says, and what the tests assert.
    var line: String {
        switch action {
        case .open: "\(Self.label) ······ \(sizeText) · Open"
        case .grant: "\(Self.label) ······ \(sizeText) · Grant…"
        case .none: "\(Self.label) ······ \(sizeText)"
        }
    }

    /// The refusal's sub-line, routed to the pane that can change the answer (nil when the
    /// Trash was read normally).
    var hint: String? {
        state == .denied ? AccessState.denied.hint(for: path) : nil
    }
}
