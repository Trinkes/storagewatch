import SwiftUI

/// The live Reclaim Progress panel — an inline takeover of the Clean tab while a run is
/// in flight, so the window stays usable and nothing is hidden behind a modal.
///
/// Header: the run stamp, the running total as the page's one big numeral, and a thin
/// vermilion progress rule. Body: one ledger row per queued item
/// (`NAME ··· STATUS [bytes]`, with the exact command or Trash move as a sub-line) and a
/// sub-panel tailing the last lines of the command that is running. Cancel finishes the
/// item in flight and skips the rest; the panel then prints the receipt and stays until
/// dismissed.
struct ReclaimPanel: View {
    @Environment(AppModel.self) private var model

    private static let outputLineHeight: CGFloat = 15
    private static let outputHeight: CGFloat = outputLineHeight * CGFloat(ReclaimQueue.outputWindow)

    private var queue: ReclaimQueue { model.reclaim }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Hairline()
                .padding(.top, 14)
            queueList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Hairline()
            outputPanel
            if queue.phase == .finished {
                footer
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 6) {
                Text("RECLAIMING — \(queue.headerStamp)")
                    .font(Ledger.caption(11))
                    .tracking(2.2)
                    .foregroundStyle(Ledger.inkSecondary)

                totalFigure

                // The thin vermilion rule: progress through the queue, nothing else.
                ProportionRule(fraction: queue.progress, color: Ledger.accent)
                    .frame(width: 360)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }

            Spacer(minLength: 24)

            VStack(alignment: .trailing, spacing: 6) {
                Text(queue.progressLabel)
                    .font(Ledger.mono(20))
                    .foregroundStyle(Ledger.ink)
                    .accessibilityLabel("\(queue.completedCount) of \(queue.total) entries processed")
                Text("of \(queue.total) entries · \(ByteFormat.string(queue.expectedBytes))")
                    .font(Ledger.mono(10))
                    .foregroundStyle(Ledger.inkTertiary)
                controls
                    .padding(.top, 4)
            }
        }
        .padding(.bottom, 12)
    }

    /// The running total — the big monospaced numeral, updated as items land.
    private var totalFigure: some View {
        let parts = Ledger.split(queue.reclaimedBytes)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(parts.numeral)
                .font(Ledger.mono(48, weight: .regular))
                .foregroundStyle(Ledger.ink)
                .accessibilityHidden(true)
                .contentTransition(.identity)
                .animation(nil, value: queue.reclaimedBytes)
            Text(parts.unit)
                .font(Ledger.mono(15))
                .foregroundStyle(Ledger.inkSecondary)
            Text(queue.phase == .finished ? "reclaimed" : "reclaimed so far")
                .font(Ledger.prose(.caption))
                .foregroundStyle(Ledger.inkTertiary)
                .padding(.leading, 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(ByteFormat.string(queue.reclaimedBytes)) reclaimed so far")
    }

    @ViewBuilder
    private var controls: some View {
        if queue.phase == .running {
            Button(queue.isCancelling ? "Cancelling ···" : "Cancel") {
                queue.cancel()
            }
            .buttonStyle(.bordered)
            .tint(Ledger.ink)
            .disabled(queue.isCancelling)
            .accessibilityHint("Finishes the entry being reclaimed, skips the rest, then prints the receipt")
        } else {
            Button("Close") {
                Task { await model.dismissReclaim() }
            }
            .buttonStyle(.borderedProminent)
            .tint(Ledger.ink)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Queue

    private var queueList: some View {
        ScrollView {
            // Plain VStack: a queue is a few dozen rows at most, and lazy stacking
            // under-renders in the offscreen capture window.
            VStack(alignment: .leading, spacing: 0) {
                SectionRule(
                    "QUEUE",
                    trailing: "\(queue.doneCount) done · \(queue.failedCount) failed"
                        + (queue.skippedCount > 0 ? " · \(queue.skippedCount) skipped" : "")
                )
                ForEach(queue.rows) { row in
                    rowView(row)
                }
            }
            .padding(.bottom, 8)
        }
        .accessibilityLabel("Reclaim queue")
    }

    private func rowView(_ row: ReclaimRow) -> some View {
        // The exact operation appears once the item has actually started.
        LedgerRow(secondary: row.status == .queued || row.status == .skipped ? nil : row.operation) {
            HStack(spacing: 8) {
                Text(row.item.name)
                    .font(Ledger.prose())
                    .foregroundStyle(Ledger.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)

                DotLeader()
                    .frame(maxWidth: .infinity)

                Text(row.statusText)
                    .font(Ledger.mono(11))
                    .foregroundStyle(statusColor(for: row))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(2)

                Text(Ledger.size(row.item.bytes))
                    .font(Ledger.mono(11))
                    .foregroundStyle(Ledger.inkSecondary)
                    .layoutPriority(2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// One accent only: vermilion is reserved for the failure state (and the reclaim
    /// controls themselves). Everything else is ink, weight or opacity.
    private func statusColor(for row: ReclaimRow) -> Color {
        switch row.status {
        case .failed: Ledger.accent
        case .done: Ledger.ink
        case .running: Ledger.ink
        case .queued, .skipped: Ledger.inkTertiary
        }
    }

    // MARK: - Live output

    private var outputPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("OUTPUT")
                    .font(Ledger.caption())
                    .tracking(1.6)
                    .foregroundStyle(Ledger.inkSecondary)
                if let title = queue.liveTitle {
                    Text(title)
                        .font(Ledger.mono(10))
                        .foregroundStyle(Ledger.inkTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if queue.isRunning && !queue.isCancelling {
                    Text("···")
                        .font(Ledger.mono(10))
                        .foregroundStyle(Ledger.inkTertiary)
                }
            }
            .padding(.top, 8)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        if queue.liveOutput.isEmpty {
                            Text("···")
                                .font(Ledger.mono(11))
                                .foregroundStyle(Ledger.inkTertiary)
                        }
                        ForEach(Array(queue.liveOutput.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(Ledger.mono(11))
                                .foregroundStyle(Ledger.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .textSelection(.enabled)
                                .id(index)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: Self.outputHeight, alignment: .topLeading)
                .onAppear { scroll(proxy, toBottom: true) }
                .onChange(of: queue.liveOutput.count) { _, _ in scroll(proxy, toBottom: true) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command output")
    }

    /// Auto-scroll: the newest line is always the one that matters.
    private func scroll(_ proxy: ScrollViewProxy, toBottom: Bool) {
        guard toBottom, let last = queue.liveOutput.indices.last else { return }
        proxy.scrollTo(last, anchor: .bottom)
    }

    // MARK: - Receipt

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
                .padding(.top, 10)
            if let receipt = queue.receipt {
                LedgerReceiptLine(receipt: receipt)
                    .padding(.top, 10)
            }
            if !queue.failedRows.isEmpty {
                SectionRule("FAILED", trailing: "\(queue.failedRows.count) entries")
                // Bounded: a long failure list must never push the receipt off the page.
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(queue.failedRows) { row in
                            HStack(alignment: .top, spacing: 10) {
                                Text("·")
                                    .font(Ledger.mono(.body))
                                    .foregroundStyle(Ledger.inkSecondary)
                                Text(row.item.name)
                                    .font(Ledger.prose(.callout))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(row.error ?? "failed")
                                    .font(Ledger.mono(10))
                                    .foregroundStyle(Ledger.accent)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 8)
                            }
                            .padding(.vertical, 3)
                            .overlay(alignment: .bottom) { Hairline() }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .frame(maxHeight: 110)
            }
        }
    }
}
