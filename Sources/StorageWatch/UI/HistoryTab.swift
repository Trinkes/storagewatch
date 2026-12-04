import AppKit
import SwiftUI

/// The History tab: every cleaning run in the log, newest first, expanding in place to
/// the items each run removed.
///
/// Strictly read-only. Nothing here writes: the log is appended by the reclaim path
/// (`ReclaimEngine`) and `HistoryStore.clear()` is test-only, so opening this tab can
/// never mutate or erase a user's history.
///
/// Header: the run count, the one big numeral (total reclaimed across runs) and the
/// average-per-run sub-line. Body: one ledger row per run with a 2px ink proportion rule
/// under the baseline, sized by the run's share of the largest run. Footer: where the log
/// lives, with a Reveal button.
struct HistoryTab: View {
    @Environment(AppModel.self) private var model

    /// Width of the trailing failure column inside an expanded run. Fixed so the bytes and
    /// method columns stay on one grid; a longer reason truncates with a tail.
    private static let failureColumn: CGFloat = 400

    private var rows: [HistoryRunRow] { HistoryLedger.rows(of: model.history) }
    private var summary: HistorySummary { HistoryLedger.summary(of: model.history) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Hairline()
            if rows.isEmpty {
                emptyState
            } else {
                list
            }
            footer
        }
        .ledgerPage()
        .task { await model.reloadHistory() }
    }

    // MARK: - Page top

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary.heading)
                .font(Ledger.caption(11))
                .tracking(2.2)
                .foregroundStyle(Ledger.inkSecondary)

            totalFigure

            if let subline = summary.subline {
                Text(subline)
                    .font(Ledger.mono(11))
                    .foregroundStyle(Ledger.inkSecondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
    }

    /// The one big moment: a 48pt monospaced numeral with the unit small beside it.
    private var totalFigure: some View {
        let parts = Ledger.split(summary.totalBytes)
        let empty = summary.isEmpty
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(parts.numeral)
                .font(Ledger.mono(48, weight: .regular))
                .foregroundStyle(empty ? Ledger.inkTertiary : Ledger.ink)
                .accessibilityHidden(true)
            Text(parts.unit)
                .font(Ledger.mono(15))
                .foregroundStyle(Ledger.inkSecondary)
            Text(empty ? "nothing reclaimed yet" : "reclaimed in total")
                .font(Ledger.prose(.caption))
                .foregroundStyle(Ledger.inkTertiary)
                .padding(.leading, 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(ByteFormat.string(summary.totalBytes)) reclaimed across \(summary.runCount) runs")
    }

    // MARK: - Runs

    private var list: some View {
        ScrollView {
            // Plain VStack: a history is a few dozen rows at most, and lazy stacking
            // under-renders in the offscreen capture window.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    rowView(row)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .ledgerPage()
        .accessibilityLabel("Cleaning runs")
    }

    private var emptyState: some View {
        LedgerEmpty(text: "no runs yet — reclaim something")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A run, with its items disclosed in place under the line.
    private func rowView(_ row: HistoryRunRow) -> some View {
        DisclosureGroup(isExpanded: expansion(for: row)) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(row.items) { item in
                    itemRow(item, reservesFailureColumn: row.hasFailures)
                }
            }
            .padding(.top, 2)
            .padding(.bottom, 2)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                line(row)
                ProportionRule(fraction: row.share, showsTrack: false)
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 34)
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityElement(children: .contain)
    }

    /// `2026-12-04 · 14:29 ······ 6 items +33.4 GB   free 6.1 → 39.5 GB`
    private func line(_ row: HistoryRunRow) -> some View {
        HStack(spacing: 8) {
            Text(row.stamp)
                .font(Ledger.mono(.body))
                .foregroundStyle(Ledger.ink)
                .fixedSize()
                .layoutPriority(2)

            DotLeader()
                .frame(maxWidth: .infinity)

            Text(row.itemsText)
                .font(Ledger.mono(11))
                .foregroundStyle(Ledger.inkSecondary)
                .fixedSize()
                .layoutPriority(2)

            // A run that gave nothing back is quiet ink, not the accent: nothing failed.
            Text(row.deltaText)
                .font(Ledger.mono(.body))
                .foregroundStyle(row.reclaimsNothing ? Ledger.inkSecondary : Ledger.ink)
                .fixedSize()
                .layoutPriority(2)

            if let freeLine = row.freeLine {
                Text(freeLine)
                    .font(Ledger.mono(11))
                    .foregroundStyle(Ledger.inkSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [
                row.stamp,
                row.itemsText,
                row.deltaText.trimmingCharacters(in: .whitespaces),
                row.freeLine,
                row.hasFailures ? "\(row.failedCount) failed" : nil,
            ]
            .compactMap { $0 }
            .joined(separator: ", ")
        )
    }

    /// A per-item sub-row: name, bytes, method stamp, and the failure reason in the accent
    /// — the only colour on the page.
    private func itemRow(_ item: HistoryItemRow, reservesFailureColumn: Bool) -> some View {
        HStack(spacing: 8) {
            Text(item.name)
                .font(Ledger.prose(.callout))
                .foregroundStyle(Ledger.ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)

            DotLeader(pointSize: 9)
                .frame(maxWidth: .infinity)
                .layoutPriority(0)

            Text(item.bytesText)
                .font(Ledger.mono(11))
                .foregroundStyle(item.failed ? Ledger.inkSecondary : Ledger.ink)
                .fixedSize()
                .layoutPriority(3)

            Text(item.methodStamp.uppercased())
                .font(Ledger.caption())
                .tracking(1.2)
                .foregroundStyle(Ledger.inkTertiary)
                .fixedSize()
                .layoutPriority(3)

            failureCell(item, reserve: reservesFailureColumn)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// The one place this page uses the accent: a failed entry's reason, on one line.
    /// Rows in a run without failures keep the column empty, so the figures above stay put.
    @ViewBuilder
    private func failureCell(_ item: HistoryItemRow, reserve: Bool) -> some View {
        if let failure = item.failure {
            Text("FAILED \(failure)")
                .font(Ledger.mono(10))
                .foregroundStyle(Ledger.accent)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: Self.failureColumn, alignment: .leading)
                .layoutPriority(2)
        } else if reserve {
            Color.clear
                .frame(width: Self.failureColumn, height: 1)
        }
    }

    private func expansion(for row: HistoryRunRow) -> Binding<Bool> {
        Binding(
            get: { model.historyExpanded.contains(row.id) },
            set: { isOn in
                if isOn { model.historyExpanded.insert(row.id) }
                else { model.historyExpanded.remove(row.id) }
            }
        )
    }

    // MARK: - Log location

    private var footer: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 10) {
                Text("LOG:")
                    .font(Ledger.caption())
                    .tracking(1.4)
                    .foregroundStyle(Ledger.inkTertiary)
                Text(model.historyFileURL.path)
                    .font(Ledger.mono(11))
                    .foregroundStyle(Ledger.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 12)
                Button("Reveal") { revealLog() }
                    .controlSize(.small)
                    .accessibilityHint("Shows the history log in Finder")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Ledger.paper)
        }
    }

    /// Reveal the log, or the folder it will be written to when there is no run yet.
    private func revealLog() {
        let url = model.historyFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
        }
    }
}
