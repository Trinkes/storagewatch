import SwiftUI

/// One-screen reclaim: every safe cache + SAFE worktree + dangling images.
///
/// Ledger page top: the reclaimable heading, the one big total under a vermilion
/// rule, then the safe items as checkbox rows. After a clean a receipt prints at
/// the bottom of the page.
struct CleanTab: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        Group {
            if model.reclaim.active {
                ReclaimPanel()
            } else {
                page
            }
        }
        .ledgerPage()
        .sheet(isPresented: $confirming) { confirmation }
    }

    /// The Clean page itself, shown whenever the live Reclaim panel is not taking over.
    private var page: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if model.showsOnboarding {
                    onboardingLine
                }
                header
                itemList
                if let receipt = model.lastReceipt {
                    receiptLine(receipt)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
    }

    // MARK: - First launch

    /// The one line that says what this app reads and what it does not. Printed once ever,
    /// dismissed once ever — the flag is set for good when the line goes away.
    private var onboardingLine: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(OnboardingStore.scanNotice)
                .font(Ledger.mono(11))
                .foregroundStyle(Ledger.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Dismiss") { model.dismissOnboarding() }
                .controlSize(.small)
                .font(Ledger.prose(.caption))
                .accessibilityLabel("Dismiss the first-launch note")
        }
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Hairline() }
    }

    // MARK: - Page top

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("RECLAIMABLE — \(Ledger.dayStamp(model.lastScanAt ?? Date()))")
                .font(Ledger.caption(11))
                .tracking(2.2)
                .foregroundStyle(Ledger.inkSecondary)

            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 4) {
                    totalFigure
                    Rectangle()
                        .fill(Ledger.accent)
                        .frame(width: 168, height: 2)
                        .padding(.top, 2)
                    diskLine
                        .padding(.top, 6)
                    trashLine
                        .padding(.top, 2)
                }

                Spacer(minLength: 24)

                VStack(alignment: .leading, spacing: 2) {
                    ledgerStat("Runs", "\(model.historyTotals.runs)")
                    ledgerStat("Items removed", "\(model.historyTotals.itemsRemoved)")
                    ledgerStat("Reclaimed so far", ByteFormat.string(model.historyTotals.bytesReclaimed))
                    ledgerStat("Local snapshots", "\(model.quickClean.localSnapshotCount)")
                }

                reclaimButton
                    .padding(.leading, 12)
            }

            Hairline()
        }
        .padding(.bottom, 4)
    }

    /// The one big moment: a 48pt monospaced numeral with the unit small beside it.
    private var totalFigure: some View {
        let parts = Ledger.split(model.quickClean.totalBytes)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(parts.numeral)
                .font(Ledger.mono(48, weight: .regular))
                .foregroundStyle(model.quickClean.totalBytes > 0 ? Ledger.ink : Ledger.inkTertiary)
                .accessibilityHidden(true)
            Text(parts.unit)
                .font(Ledger.mono(15))
                .foregroundStyle(Ledger.inkSecondary)
            Text(model.quickClean.totalBytes > 0 ? "reclaimable now" : "nothing reclaimable")
                .font(Ledger.prose(.caption))
                .foregroundStyle(Ledger.inkTertiary)
                .padding(.leading, 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(ByteFormat.string(model.quickClean.totalBytes)) reclaimable now")
    }

    private var diskLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("\(ByteFormat.string(model.disk.freeBytes)) free")
                    .font(Ledger.mono(.callout))
                    .foregroundStyle(model.isLowSpace ? Ledger.accent : Ledger.inkSecondary)
                Text("of \(ByteFormat.string(model.disk.totalBytes)) · \(Int((model.disk.usedFraction * 100).rounded()))% used")
                    .font(Ledger.mono(11))
                    .foregroundStyle(Ledger.inkTertiary)
            }
            ProportionRule(fraction: model.disk.usedFraction, color: model.isLowSpace ? Ledger.accent : Ledger.ink)
                .frame(width: 260)
        }
    }

    /// The Trash line: `TRASH ······ 4.2 GB · Open`, in secondary ink under the free-space
    /// line. One action, and it is not a delete — StorageWatch never empties the Trash, it
    /// only opens it. A refusal says `no access` and offers `Grant…` instead.
    private var trashLine: some View {
        let row = model.trashRow
        return HStack(spacing: 8) {
            Text(TrashRow.label)
                .font(Ledger.caption())
                .tracking(1.4)
                .foregroundStyle(Ledger.inkSecondary)
            DotLeader(pointSize: 9)
            Text(row.sizeText)
                .font(Ledger.mono(.callout))
                .foregroundStyle(Ledger.inkSecondary)
                .fixedSize()
            if row.action == .open {
                Button("Open") { Trash.openInFinder() }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .font(Ledger.prose(.caption))
                    .help("Open the Trash in Finder — StorageWatch never empties it")
                    .accessibilityLabel("Open the Trash in Finder")
            } else if row.action == .grant {
                GrantAccessButton(path: row.path)
                    .help(row.hint ?? AccessState.grantHint)
            }
        }
        .frame(width: 260, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.line)
    }

    private func ledgerStat(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label.uppercased())
                .font(Ledger.caption())
                .tracking(1.4)
                .foregroundStyle(Ledger.inkTertiary)
            DotLeader(pointSize: 9)
                .frame(width: 26)
            Text(value)
                .font(Ledger.mono(.callout))
                .foregroundStyle(Ledger.ink)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private var reclaimButton: some View {
        Button {
            confirming = true
        } label: {
            Text(model.selectedBytes > 0 ? "Reclaim \(ByteFormat.string(model.selectedBytes))" : "Nothing selected")
                .font(Ledger.prose(.body, weight: .medium))
                .foregroundStyle(Ledger.onAccent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderedProminent)
        .ledgerAccent()
        .disabled(model.selectedBytes == 0 || model.isReclaiming)
        .accessibilityHint("Opens a confirmation listing every item that will be moved to the Trash")
    }

    // MARK: - Safe items

    private var itemList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("SAFE ITEMS")
                    .font(Ledger.caption(11))
                    .tracking(2)
                    .foregroundStyle(Ledger.inkSecondary)
                Text("\(model.quickClean.items.count) entries")
                    .font(Ledger.mono(10))
                    .foregroundStyle(Ledger.inkTertiary)
                Spacer()
                Toggle("Select all", isOn: selectAllBinding)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .font(Ledger.prose(.caption))
                Button(model.isScanningCaches ? "···" : "Rescan") {
                    Task { await model.rescanAll() }
                }
                .controlSize(.small)
                .font(Ledger.prose(.caption))
                .disabled(model.isScanningCaches || model.isScanningWorktrees)
                .help("Measure everything again. Clears this session's refusals.")
            }
            .padding(.top, 16)
            .padding(.bottom, 2)

            if model.quickClean.items.isEmpty {
                LedgerEmpty(
                    text: model.isScanningCaches || model.isScanningWorktrees
                        ? "measuring ···"
                        : "nothing to reclaim — disk healthy",
                    detail: model.isScanningCaches || model.isScanningWorktrees
                        ? nil
                        : "Run a rescan, or clean items individually from the Caches and Worktrees tabs."
                )
                .padding(.top, 20)
            } else {
                ForEach(model.quickClean.items) { item in
                    row(item)
                }
            }
        }
    }

    private func row(_ item: QuickCleanItem) -> some View {
        LedgerRow(secondary: item.detail, note: kindLabel(item)) {
            HStack(spacing: 10) {
                Toggle("", isOn: binding(for: item))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                LedgerLine(
                    name: item.name,
                    size: Ledger.size(item.bytes),
                    age: ageColumn(for: item)
                )
            }
        }
    }

    /// Age column for a quick-clean row, resolved from the underlying cache entry or
    /// worktree so the ledger keeps its grid.
    private func ageColumn(for item: QuickCleanItem) -> String? {
        switch item.kind {
        case .cache, .docker:
            let cacheID = item.id == "quick:docker" ? "docker-dangling" : item.id.dropFirst("quick:cache:".count)
            guard let entry = model.caches.first(where: { $0.id == cacheID }) else { return nil }
            return Ledger.age(entry.lastModified)
        case .worktree:
            guard let path = item.path,
                  let worktree = model.worktreeScan.worktrees.first(where: { $0.path == path }) else { return nil }
            return Ledger.age(days: worktree.idleDays)
        }
    }

    private func kindLabel(_ item: QuickCleanItem) -> String {
        if item.requiresDaemon { return "needs Docker daemon" }
        switch item.kind {
        case .cache: return item.command == nil ? "Trash" : "maintainer command"
        case .worktree: return "Trash + git worktree prune"
        case .docker: return "docker image prune"
        }
    }

    private func binding(for item: QuickCleanItem) -> Binding<Bool> {
        Binding(
            get: { model.selectedQuickIDs.contains(item.id) },
            set: { isOn in
                if isOn { model.selectedQuickIDs.insert(item.id) }
                else { model.selectedQuickIDs.remove(item.id) }
            }
        )
    }

    private var selectAllBinding: Binding<Bool> {
        Binding(
            get: { !model.quickClean.items.isEmpty && model.selectedQuickIDs.count == model.quickClean.items.count },
            set: { isOn in
                model.selectedQuickIDs = isOn ? Set(model.quickClean.items.map(\.id)) : []
            }
        )
    }

    // MARK: - Receipt

    /// Delight #1: the receipt line printed after a clean.
    private func receiptLine(_ receipt: LedgerReceipt) -> some View {
        VStack(spacing: 0) {
            Hairline()
            LedgerReceiptLine(receipt: receipt)
                .padding(.top, 10)
        }
    }

    // MARK: - Confirmation

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reclaim \(ByteFormat.string(model.selectedBytes))?")
                .font(Ledger.prose(.title2, weight: .semibold))
            Text("Exactly these items will be removed. Everything goes to the Trash unless a maintainer command is listed — those commands delete permanently but are the tool's own supported cleanup.")
                .font(Ledger.prose(.callout))
                .foregroundStyle(Ledger.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.quickCleanSelection) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Text("·")
                                .font(Ledger.mono(.body))
                                .foregroundStyle(Ledger.inkSecondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name).font(Ledger.prose())
                                Text(item.detail)
                                    .font(Ledger.mono(10))
                                    .foregroundStyle(Ledger.inkSecondary)
                                    .textSelection(.enabled)
                            }
                            Spacer()
                            Text(Ledger.size(item.bytes))
                                .font(Ledger.mono(.body))
                        }
                        .padding(.vertical, 4)
                        .overlay(alignment: .bottom) { Hairline() }
                    }
                }
                .padding(.horizontal, 10)
            }
            .frame(maxHeight: 260)
            .ledgerPage()

            HStack {
                Spacer()
                Button("Cancel") { confirming = false }
                    .keyboardShortcut(.cancelAction)
                Button(model.isReclaiming ? "Reclaiming…" : "Reclaim \(ByteFormat.string(model.selectedBytes))") {
                    confirming = false
                    model.reclaimSelected()
                }
                .buttonStyle(.borderedProminent)
                .ledgerAccent()
                .disabled(model.isReclaiming)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(Ledger.paper)
    }
}
