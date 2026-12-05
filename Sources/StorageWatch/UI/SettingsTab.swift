import SwiftUI

/// Scan roots, alert threshold, staleness window and the Trash/command policy.
/// Plain native controls on paper — no cards, sections are small-caps rules.
struct SettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var newRoot = ""

    private var thresholdGB: Binding<Double> {
        Binding(
            get: { Double(model.settings.alertThresholdBytes) / 1_000_000_000 },
            set: { value in
                model.updateSettings { settings in settings.alertThresholdBytes = Int64(value * 1_000_000_000) }
            }
        )
    }

    private var staleDays: Binding<Double> {
        Binding(
            get: { model.settings.staleDays },
            set: { value in model.updateSettings { settings in settings.staleDays = value } }
        )
    }

    private var pollInterval: Binding<Double> {
        Binding(
            get: { Double(model.settings.pollIntervalSeconds) },
            set: { value in model.updateSettings { settings in settings.pollIntervalSeconds = Int(value) } }
        )
    }

    private var genericLimit: Binding<Double> {
        Binding(
            get: { Double(model.settings.genericCacheLimit) },
            set: { value in model.updateSettings { settings in settings.genericCacheLimit = Int(value) } }
        )
    }

    private var sampleInterval: Binding<SampleInterval> {
        Binding(
            get: { model.settings.sampleInterval },
            set: { value in model.updateSettings { settings in settings.sampleInterval = value } }
        )
    }

    private var menuBarStyle: Binding<MenuBarStyle> {
        Binding(
            get: { model.settings.menuBarStyle },
            set: { value in model.updateSettings { settings in settings.menuBarStyle = value } }
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                SectionRule("Disk alert")

                field("Warn when free space drops below", value: String(format: "%.0f GB", thresholdGB.wrappedValue), warning: model.isLowSpace) {
                    Slider(value: thresholdGB, in: 1...100, step: 1)
                }

                fieldRow("Poll interval") {
                    Stepper("\(model.settings.pollIntervalSeconds) s", value: pollInterval, in: 15...900, step: 15)
                }
                fieldRow("Per-app breakdown of ~/Library/Caches") {
                    Toggle("", isOn: Binding(
                        get: { model.settings.includeGenericCacheBreakdown },
                        set: { value in model.updateSettings { settings in settings.includeGenericCacheBreakdown = value } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                }
                fieldRow("Top app caches listed") {
                    Stepper("\(model.settings.genericCacheLimit)", value: genericLimit, in: 5...100, step: 5)
                }

                SectionRule("Menu bar")

                fieldRow("Menu bar item") {
                    Picker("", selection: menuBarStyle) {
                        ForEach(MenuBarStyle.ordered, id: \.self) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .accessibilityLabel("Menu bar item style")
                }
                noteRow("Compact: the free-space figure in whole gigabytes with its unit attached (`41 GB`), as one line of the menu bar's own text at the menu bar's own size and colour — no glyph, no smaller type. It stays neutral while there is room and while the disk is only filling up, and the whole line turns vermilion at the alert tier (below the alert threshold or from \(MenuBarGauge.alertPercent)% used). Stack: the same figure drawn big over `GB free` drawn small, as one image so the two lines cannot drift; the figure is always the menu bar's own label colour and only the caption takes the pressure hue (amber from \(MenuBarGauge.busyPercent)%, vermilion from \(MenuBarGauge.alertPercent)% or below the alert threshold). Bar: a slim 18 × 6 pt track filled left to right with used capacity, next to the free-space figure in whole gigabytes (`41 GB`); only the fill carries the pressure colour, the track and the digits stay the menu bar's own inks. Disk: a 16 pt drive that fills from the bottom, its fill coloured by the same tiers. Text: the free-space figure. Percent: used capacity as `91%`. The exact numbers are never more than a hover or a click away: they are the tooltip and the first line of the menu.")

                SectionRule("Worktrees")

                field("Idle threshold for SAFE verdict", value: String(format: "%.0f days", staleDays.wrappedValue)) {
                    Slider(value: staleDays, in: 0...90, step: 1)
                }
                noteRow("A linked worktree is SAFE only when it is clean, merged (or squash-merged) into the default branch, unlocked and idle for longer than this.")

                SectionRule("Deletion policy")

                fieldRow("Always use the Trash (skip maintainer commands)") {
                    Toggle("", isOn: Binding(
                        get: { model.settings.preferTrashOverCommands },
                        set: { value in model.updateSettings { settings in settings.preferTrashOverCommands = value } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                }
                noteRow("Off: package managers clean themselves (`uv cache clean`, `brew cleanup -s`) which deletes permanently. On: cache directories are moved to the Trash instead. The Trash itself is never emptied by StorageWatch.")

                SectionRule("Protected folders", trailing: "\(model.settings.protectedFolders.count) of \(ProtectedFolder.allCases.count) on")

                ForEach(ProtectedFolder.allCases, id: \.self) { folder in
                    fieldRow(folder.title) {
                        Toggle("", isOn: Binding(
                            get: { model.settings.isAllowed(folder) },
                            set: { value in model.setProtectedFolder(folder, enabled: value) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                    }
                }
                noteRow("macOS asks you once per folder before any app may read these. Off: StorageWatch never reads the folder at all — no scan, no size, no prompt — and rows for it print `off — enable`. On: it is scanned like anywhere else.")
                noteRow("If you deny the prompt, the row prints `no access` with a Grant… button, and the app leaves that folder alone until you press Rescan. Everything under ~/Library is always scanned — those caches are what the app is for.")

                SectionRule("Scan roots", trailing: "\(model.settings.scanRoots.count)")

                ForEach(model.settings.scanRoots, id: \.self) { root in
                    HStack(spacing: 10) {
                        Text(root)
                            .font(Ledger.mono(.callout))
                            .foregroundStyle(Ledger.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(role: .destructive) {
                            model.updateSettings { settings in
                                settings.scanRoots.removeAll { $0 == root }
                            }
                        } label: {
                            Text("REMOVE")
                                .font(Ledger.caption())
                                .tracking(1.2)
                                .foregroundStyle(Ledger.accent)
                        }
                        .buttonStyle(.borderless)
                        .disabled(model.settings.scanRoots.count <= 1)
                    }
                    .frame(minHeight: 28)
                    .padding(.vertical, 4)
                    .overlay(alignment: .bottom) { Hairline() }
                }

                HStack(spacing: 10) {
                    TextField("add root, e.g. ~/src or /Volumes/External/repos", text: $newRoot)
                        .textFieldStyle(.roundedBorder)
                        .font(Ledger.mono(.callout))
                        .onSubmit(addRoot)
                    Button("Add", action: addRoot)
                        .disabled(newRoot.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.vertical, 8)

                SectionRule("History")

                figureRow("Runs recorded", "\(model.historyTotals.runs)")
                figureRow("Items removed", "\(model.historyTotals.itemsRemoved)")
                figureRow("Reclaimed", ByteFormat.string(model.historyTotals.bytesReclaimed))
                noteRow("Stored at ~/Library/Application Support/StorageWatch/history.json")

                SectionRule("Trend sampling")

                fieldRow("Sample every") {
                    Picker("", selection: sampleInterval) {
                        ForEach(SampleInterval.ordered, id: \.self) { interval in
                            Text(interval.label).tag(interval)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Trend sample interval")
                }
                figureRow("Samples recorded", "\(model.samples.count)")
                noteRow("Each sample stores free space and the size of every tracked item, so the History tab can plot how they move. A sample is also taken at launch, right after a reclaim, and by --sample-now. Samples are kept for 730 days.")
                noteRow("Stored at ~/Library/Application Support/StorageWatch/samples.jsonl")
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .ledgerPage()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Rows

    /// Label on the left, native control on the right, hairline underneath.
    private func fieldRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(Ledger.prose())
            Spacer(minLength: 16)
            control()
        }
        .frame(minHeight: 28, alignment: .leading)
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) { Hairline() }
    }

    /// A label with its monospace figure, then a full-width control beneath.
    /// `warning` promotes the figure and the control to the single accent colour.
    private func field<Control: View>(_ label: String, value: String, warning: Bool = false, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(label).font(Ledger.prose())
                Spacer()
                Text(value)
                    .font(Ledger.mono(.callout))
                    .foregroundStyle(warning ? Ledger.accent : Ledger.ink)
            }
            control()
                .frame(maxWidth: 420, alignment: .leading)
                .tint(warning ? Ledger.accent : Ledger.ink)
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Hairline() }
    }

    /// Prose explanation, printed quiet and small.
    private func noteRow(_ text: String) -> some View {
        Text(text)
            .font(Ledger.prose(.caption))
            .foregroundStyle(Ledger.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .overlay(alignment: .bottom) { Hairline() }
    }

    /// Small-caps label dotted to a monospace figure.
    private func figureRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(label.uppercased())
                .font(Ledger.caption())
                .tracking(1.4)
                .foregroundStyle(Ledger.inkSecondary)
            DotLeader(pointSize: 9)
            Text(value)
                .font(Ledger.mono(.callout))
                .fixedSize()
        }
        .frame(minHeight: 26, alignment: .leading)
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityElement(children: .combine)
    }

    private func addRoot() {
        let trimmed = newRoot.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        model.updateSettings { settings in
            if !settings.scanRoots.contains(trimmed) { settings.scanRoots.append(trimmed) }
        }
        newRoot = ""
    }
}
