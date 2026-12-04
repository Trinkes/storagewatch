import AppKit
import SwiftUI

/// Git worktree inventory with SAFE / REVIEW / KEEP verdicts, printed as ledger rows.
/// The verdict is a stamp: SAFE in vermilion outline, tilted like a rubber stamp.
struct WorktreesTab: View {
    @Environment(AppModel.self) private var model
    @State private var confirmTarget: WorktreeInfo?
    @State private var confirmationText = ""

    private var grouped: [(verdict: WorktreeVerdict, items: [WorktreeInfo])] {
        WorktreeVerdict.allCases.compactMap { verdict in
            let items = model.worktreeScan.worktrees.filter { $0.verdict == verdict }
            return items.isEmpty ? nil : (verdict, items)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Hairline()

            if model.isScanningWorktrees && model.worktreeScan.worktrees.isEmpty {
                LedgerMeasuring(text: "discovering repositories")
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if model.worktreeScan.worktrees.isEmpty {
                LedgerEmpty(
                    text: "no worktrees found",
                    detail: "Scanned: \(model.settings.scanRoots.joined(separator: ", ")). Add roots in Settings."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(grouped, id: \.verdict) { section in
                            SectionRule(section.verdict.label, trailing: headerNote(section.verdict))
                            ForEach(section.items) { worktree in
                                row(worktree)
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                }
                .ledgerPage()
            }
        }
        .ledgerPage()
        .sheet(item: $confirmTarget) { worktree in
            confirmSheet(worktree)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("WORKTREES")
                .font(Ledger.caption(11))
                .tracking(2)
                .foregroundStyle(Ledger.inkSecondary)
            Text("\(model.worktreeScan.worktrees.count) found")
                .font(Ledger.mono(11))
                .foregroundStyle(Ledger.inkTertiary)
            Text("\(ByteFormat.string(model.worktreeScan.totalBytes)) used")
                .font(Ledger.mono(11))
                .foregroundStyle(Ledger.inkTertiary)
            Text("\(ByteFormat.string(model.worktreeScan.reclaimableBytes)) reclaimable")
                .font(Ledger.mono(11))
                .foregroundStyle(model.worktreeScan.reclaimableBytes > 0 ? Ledger.accent : Ledger.inkTertiary)
            Spacer()
            Button(model.isScanningWorktrees ? "···" : "Rescan") {
                Task { await model.rescanWorktrees() }
            }
            .disabled(model.isScanningWorktrees)
            .help("Discover repositories again. Clears this session's refusals.")
        }
        .padding(16)
    }

    private func headerNote(_ verdict: WorktreeVerdict) -> String {
        switch verdict {
        case .safe: "clean, merged and idle — removal offered"
        case .review: "needs your judgement; type REMOVE to confirm"
        case .keep: "main working copies, never removed"
        }
    }

    @ViewBuilder
    private func row(_ worktree: WorktreeInfo) -> some View {
        LedgerRow(secondary: worktree.path, note: note(for: worktree), indent: worktree.verdict == .keep ? 16 : 0) {
            LedgerLine(
                name: (worktree.path as NSString).lastPathComponent,
                badge: worktree.access.label ?? (worktree.verdict == .keep ? nil : worktree.branch),
                badgeColor: worktree.access == .ok ? Ledger.inkTertiary : Ledger.inkSecondary,
                size: worktree.access == .ok ? Ledger.size(worktree.sizeBytes) : Ledger.blank,
                sizeColor: worktree.access == .ok ? Ledger.ink : Ledger.inkSecondary,
                age: Ledger.age(days: worktree.idleDays)
            ) {
                actions(for: worktree)
            }
        }
    }

    /// Flags and the verdict reason, kept monochrome except warnings. A row that could not
    /// be measured leads with why.
    private func note(for worktree: WorktreeInfo) -> String {
        var parts: [String] = []
        if let hint = worktree.access.hint(for: worktree.path) { parts.append(hint) }
        parts.append(worktree.merged.label)
        if worktree.dirty { parts.append("dirty") }
        if worktree.locked { parts.append("locked") }
        if worktree.prunable { parts.append("prunable") }
        parts.append(worktree.reason)
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder
    private func actions(for worktree: WorktreeInfo) -> some View {
        HStack(spacing: 8) {
            // An unmeasured worktree is never offered for removal — only for granting.
            switch worktree.access {
            case .denied:
                GrantAccessButton(path: worktree.path)
            case .off:
                if let folder = ProtectedFolder.containing(worktree.path) {
                    EnableFolderButton(folder: folder)
                }
            case .ok:
                if worktree.verdict != .keep {
                    VerdictBadge(verdict: worktree.verdict)
                        .padding(.trailing, 2)
                }
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree.path)])
                }
                .controlSize(.small)
                if worktree.verdict != .keep {
                    Button(worktree.verdict == .safe ? "Remove…" : "Force remove…") {
                        confirmationText = ""
                        confirmTarget = worktree
                    }
                    .controlSize(.small)
                    .ledgerAccent()
                }
            }
        }
        .padding(.leading, 6)
    }

    private func confirmSheet(_ worktree: WorktreeInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("Remove worktree?")
                    .font(Ledger.prose(.title2, weight: .semibold))
                Spacer()
                VerdictBadge(verdict: worktree.verdict)
            }
            Text(worktree.path)
                .font(Ledger.mono(.callout))
                .textSelection(.enabled)
            Text("\(ByteFormat.string(worktree.sizeBytes)) · branch \(worktree.branch) · \(worktree.merged.label)")
                .font(Ledger.mono(11))
                .foregroundStyle(Ledger.inkSecondary)

            Text("The directory is moved to the Trash first, then `git worktree prune` clears its record in \(worktree.repo). Nothing is deleted permanently and the Trash is never emptied by StorageWatch.")
                .font(Ledger.prose(.callout))
                .foregroundStyle(Ledger.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if worktree.verdict == .review {
                Hairline()
                Text("This worktree is marked REVIEW: \(worktree.reason)")
                    .font(Ledger.mono(11).weight(.medium))
                    .foregroundStyle(Ledger.accent)
                TextField("Type REMOVE to confirm", text: $confirmationText)
                    .textFieldStyle(.roundedBorder)
                    .font(Ledger.mono(.callout))
            }

            HStack {
                Spacer()
                Button("Cancel") { confirmTarget = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Move to Trash") {
                    confirmTarget = nil
                    Task { await model.removeWorktree(worktree) }
                }
                .buttonStyle(.borderedProminent)
                .ledgerAccent()
                .disabled(worktree.verdict == .review && confirmationText != "REMOVE")
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(Ledger.paper)
    }
}
