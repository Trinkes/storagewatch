import Foundation
import Testing
@testable import StorageWatch

/// The trend sampler's storage layer: the JSONL round-trip, corrupt-line tolerance and the
/// retention trim. Every file here is a scratch one — the real `samples.jsonl` is never
/// opened.
struct SampleStoreTests {
    private let gb: Int64 = 1_000_000_000
    private let mb: Int64 = 1_000_000
    private let day: TimeInterval = 86_400
    /// A fixed "now", so the retention window is exercised without depending on the clock.
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func sample(_ epoch: Double, free: Int64, items: [String: Int64] = [:]) -> SampleRecord {
        SampleRecord(t: Date(timeIntervalSince1970: epoch), free: free, items: items)
    }

    @Test("samples round-trip through the JSONL log")
    func roundTrip() async throws {
        let store = SampleStore.temporary()
        defer { Task { await store.clear() } }

        let records = [
            sample(1_700_000_000 - 3 * day, free: 40 * gb, items: ["uv": 7 * gb, "npm": 700 * mb]),
            sample(1_700_000_000 - 2 * day, free: 33 * gb, items: ["uv": 6 * gb]),
            sample(1_700_000_000 - 1 * day, free: 51 * gb, items: [:]),
        ]
        #expect(await store.write(records, now: now))
        let read = await store.read()
        #expect(read == records)
        // Always ordered oldest first, whatever the caller passed.
        #expect(read.map(\.free) == [40 * gb, 33 * gb, 51 * gb])
        #expect(await store.newestDate() == records.map(\.t).max())

        // Appending keeps what is there and adds one line.
        _ = await store.append(sample(1_700_000_000, free: 12 * gb, items: ["homebrew": 2 * gb]), now: now)
        let grown = await store.read()
        #expect(grown.count == 4)
        #expect(grown.last?.free == 12 * gb)
        #expect(grown.last?.items == ["homebrew": 2 * gb])
    }

    @Test("one line per sample, stamped with epoch seconds")
    func lineFormat() async throws {
        let store = SampleStore.temporary()
        defer { Task { await store.clear() } }

        _ = await store.append(sample(1_700_000_000, free: 40 * gb, items: ["uv": 7 * gb]), now: now)
        _ = await store.append(sample(1_700_003_600, free: 39 * gb, items: [:]), now: now)
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        let lines = text.split(whereSeparator: \.isNewline)
        #expect(lines.count == 2)
        // The documented shape: {"t": epochSeconds, "free": bytes, "items": {...}}
        #expect(lines[0].contains(#""t":1700000000"#))
        #expect(lines[0].contains(#""free":40000000000"#))
        #expect(lines[0].contains(#""items":{"uv":7000000000}"#))
        // `t` is a number, not the history log's ISO-8601 string.
        #expect(!lines[0].contains(#""t":""#))
    }

    @Test("corrupt lines are skipped instead of hiding the log")
    func corruptLines() async throws {
        let store = SampleStore.temporary()
        defer { Task { await store.clear() } }

        let good = #"{"t":1700000000,"free":40000000000,"items":{"uv":7000000000}}"#
        let newer = #"{"t":1700003600,"free":39000000000,"items":{}}"#
        try FileManager.default.createDirectory(
            at: store.fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try """
        \(good)
        not json at all
        {"t":1700007200,"free":
        [1,2,3]
        {"free":38000000000,"items":{}}
        {"t":"not-a-date","free":38000000000}
        {"t":1700010800,"free":"plenty"}
        \(newer)

        """.write(to: store.fileURL, atomically: true, encoding: .utf8)

        let read = await store.read()
        #expect(read.count == 2)
        #expect(read.map(\.free) == [40 * gb, 39 * gb])
        // A stamp that cannot be placed on a time axis is not a sample; neither is a
        // missing or non-numeric `free`. The two survivors are the two well-formed lines.
        #expect(read.last?.t == Date(timeIntervalSince1970: 1_700_003_600))
    }

    @Test("appending drops samples older than the retention window")
    func retentionTrim() async throws {
        let store = SampleStore.temporary()
        defer { Task { await store.clear() } }

        let old = sample(now.timeIntervalSince1970 - 800 * day, free: 44 * gb)
        let edge = sample(now.timeIntervalSince1970 - 729 * day, free: 43 * gb)
        let recent = sample(now.timeIntervalSince1970 - 30 * day, free: 42 * gb)
        // Seeded past the trim, so the file really holds the stale record first.
        #expect(SampleStore.write([old, edge, recent], to: store.fileURL, trimmingTo: nil))
        #expect(await store.read().count == 3)

        // The 800-day-old sample goes when a new one is appended; the 729-day one stays.
        _ = await store.append(sample(now.timeIntervalSince1970, free: 41 * gb), now: now)
        let read = await store.read()
        #expect(read.count == 3)
        #expect(read.map(\.free) == [43 * gb, 42 * gb, 41 * gb])
        #expect(!read.contains { $0.t == old.t })

        #expect(SampleStore.retentionDays == 730)
        #expect(SampleStore.retaining([old, edge, recent], now: now).count == 2)
    }

    @Test("the fake trend covers 60 days with one dip below the alert threshold")
    func fakeSeed() throws {
        let records = Fake.samples(now: now)
        #expect(records.count >= 30)
        // 60 days wide, oldest first, ending on the fake volume's current free space so the
        // chart and the status bar agree.
        #expect(abs(records.first!.t.timeIntervalSince(now) + 60 * day) < 1)
        #expect(records.last?.t == now)
        #expect(records.last?.free == Fake.disk.freeBytes)
        #expect(records.map(\.t) == records.map(\.t).sorted())

        // Exactly one contiguous run of below-threshold samples, at the newest end.
        let threshold = AppSettings.default.alertThresholdBytes
        let below = records.map { $0.free <= threshold }
        #expect(below.contains(true))
        #expect(below.first == false)
        #expect(below.last == true)
        #expect(zip(below, below.dropFirst()).filter { $0 != $1 }.count == 1)
        // Every sample carries items, and the newest one shows the post-reclaim uv cache.
        #expect(records.allSatisfy { !$0.items.isEmpty })
        #expect(records.last!.items["uv"]! < records.first!.items["uv"]!)
    }
}

/// Lets a test hold a sampling pass open so it can observe the single-flight guard.
private actor PassGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var entered = false

    /// Called from inside the pass: announces it has started, then waits to be released.
    func enterAndWait() async {
        entered = true
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func waitUntilEntered() async {
        while !entered {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func release() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

/// The sampler's decisions: when a sample is due, what a sample carries, and the triggers
/// that call it. Hermetic — sources are stubs and every store is a scratch file.
@MainActor
struct TrendSamplerTests {
    private let gb: Int64 = 1_000_000_000
    private let mb: Int64 = 1_000_000
    private let day: TimeInterval = 86_400

    @Test("the interval gate skips a sample that is still fresh")
    func intervalGating() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // Nothing sampled yet: due.
        #expect(SamplePolicy.isDue(now: now, newest: nil, interval: .twelveHours))
        // One hour old: too fresh for any of the intervals.
        let fresh = now.addingTimeInterval(-3_600)
        #expect(!SamplePolicy.isDue(now: now, newest: fresh, interval: .sixHours))
        #expect(!SamplePolicy.isDue(now: now, newest: fresh, interval: .twelveHours))
        // Seven hours old: past 6h, still inside 12h.
        let older = now.addingTimeInterval(-7 * 3_600)
        #expect(SamplePolicy.isDue(now: now, newest: older, interval: .sixHours))
        #expect(!SamplePolicy.isDue(now: now, newest: older, interval: .twelveHours))
        // Exactly one interval old: due.
        #expect(SamplePolicy.isDue(now: now, newest: now.addingTimeInterval(-6 * 3_600), interval: .sixHours))
        #expect(!SamplePolicy.isDue(now: now, newest: now.addingTimeInterval(-23 * 3_600), interval: .twentyFourHours))
        #expect(SamplePolicy.isDue(now: now, newest: now.addingTimeInterval(-24 * 3_600), interval: .twentyFourHours))
        // Off is never due, however stale the newest sample is.
        #expect(!SamplePolicy.isDue(now: now, newest: now.addingTimeInterval(-30 * self.day), interval: .off))
        #expect(!SamplePolicy.isDue(now: now, newest: nil, interval: .off))

        // The settings surface exposes exactly the documented choices.
        #expect(SampleInterval.allCases.count == 4)
        #expect(SampleInterval.default == .twelveHours)
        #expect(SampleInterval.ordered == [.sixHours, .twelveHours, .twentyFourHours, .off])
        #expect(SampleInterval.sixHours.seconds == 21_600)
        #expect(SampleInterval.twelveHours.seconds == 43_200)
        #expect(SampleInterval.twentyFourHours.seconds == 86_400)
        #expect(SampleInterval.off.seconds == nil)
        #expect(SampleInterval.sixHours < .twelveHours)
        #expect(SampleInterval.twentyFourHours < .off)
    }

    @Test("the sampler writes when due, skips when fresh, and never stacks")
    func samplerGates() async throws {
        let store = SampleStore.temporary()
        defer { Task { await store.clear() } }
        let sampler = TrendSampler(store: store, interval: .sixHours)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var collected = 0
        sampler.source = { _ in
            collected += 1
            return SampleInputs(freeBytes: 30 * self.gb, items: ["uv": 2 * self.gb])
        }

        // Nothing on disk yet: the launch trigger samples.
        let first = await sampler.sample(trigger: .launch, now: now)
        #expect(first?.free == 30 * self.gb)
        #expect(collected == 1)
        #expect(await store.count() == 1)

        // Two hours later at a 6h interval: not due, and the source is never even called.
        #expect(await sampler.sample(trigger: .timer, now: now.addingTimeInterval(2 * 3_600)) == nil)
        #expect(collected == 1)
        #expect(await store.count() == 1)

        // Past the interval: due again.
        #expect(await sampler.sample(trigger: .timer, now: now.addingTimeInterval(7 * 3_600)) != nil)
        #expect(collected == 2)
        #expect(await store.count() == 2)

        // A scan already running: the source answers nil, so nothing is written.
        sampler.source = { _ in nil }
        #expect(await sampler.sample(trigger: .timer, now: now.addingTimeInterval(20 * 3_600)) == nil)
        #expect(await store.count() == 2)

        // Switched off: no scheduled trigger runs at all, but an explicit --sample-now does.
        sampler.update(interval: .off)
        sampler.source = { _ in SampleInputs(freeBytes: 1 * self.gb, items: [:]) }
        #expect(await sampler.sample(trigger: .reclaim, force: true, now: now.addingTimeInterval(40 * 3_600)) == nil)
        #expect(await sampler.sample(trigger: .cli, force: true, now: now.addingTimeInterval(40 * 3_600)) != nil)
        #expect(await store.count() == 3)
    }

    @Test("a sampling pass is never re-entered")
    func singleFlight() async throws {
        let store = SampleStore.temporary()
        defer { Task { await store.clear() } }
        let sampler = TrendSampler(store: store, interval: .sixHours)
        let gate = PassGate()
        // The source stays inside the pass until the test releases it, so a second trigger
        // arriving mid-pass sees `isSampling` and backs off instead of stacking.
        sampler.source = { _ in
            await gate.enterAndWait()
            return SampleInputs(freeBytes: 5 * self.gb, items: [:])
        }
        #expect(!sampler.isSampling)
        let pass = Task { await sampler.sample(trigger: .timer) }
        await gate.waitUntilEntered()
        #expect(sampler.isSampling)
        #expect(await sampler.sample(trigger: .reclaim, force: true) == nil)
        await gate.release()
        #expect(await pass.value != nil)
        #expect(!sampler.isSampling)
        #expect(await store.count() == 1)
    }

    @Test("a finished reclaim lands on the trend immediately")
    func reclaimTriggersSample() async throws {
        let history = HistoryStore.temporary()
        defer { Task { await history.clear() } }
        let store = SampleStore.temporary()
        defer { Task { await store.clear() } }

        let sampler = TrendSampler(store: store, interval: .twentyFourHours)
        var seen: [SampleRecord] = []
        sampler.source = { trigger in
            SampleInputs(
                freeBytes: trigger == .reclaim ? 25 * self.gb : 4 * self.gb,
                items: ["uv": 100 * self.mb]
            )
        }
        sampler.onSample = { record in seen.append(record) }

        // A sample one hour ago closes the 24h gate: nothing is due for hours.
        _ = await store.append(SampleRecord(t: Date(), free: 4 * self.gb, items: [:]))
        await sampler.prime()
        #expect(!sampler.isDue())

        let queue = ReclaimQueue(
            stepper: FakeReclaimStepper(delay: 0.01...0.02),
            history: history,
            sampler: sampler
        )
        queue.start(items: [
            QuickCleanItem(id: "quick:cache:uv", kind: .cache, name: "uv cache", path: "/tmp/uv", bytes: 7 * self.gb, detail: "")
        ])
        await queue.waitForCompletion()

        // The reclaim forced its own sample anyway — that is the point of trigger (3).
        let stored = await store.read()
        #expect(stored.count == 2)
        #expect(seen.count == 1)
        #expect(stored.last == seen.first)
        #expect(stored.last?.free == 25 * self.gb)
        #expect(stored.last?.items == ["uv": 100 * self.mb])
        // The history run and the sample are both recorded, and the fresh stamp keeps the
        // gate closed.
        #expect(await history.read().count == 1)
        #expect(!sampler.isDue())
    }

    @Test("a sample carries catalog caches and linked worktrees, never zero or missing ones")
    func capturedItems() {
        let caches = Fake.caches()
        let worktrees = Fake.worktrees()
        let items = SamplePolicy.items(caches: caches, worktrees: worktrees)

        // Every CacheCatalog entry that exists and is non-empty, keyed by id.
        #expect(items["uv"] == 7_800 * self.mb)
        #expect(items["homebrew"] == 2_900 * self.mb)
        // `cargo` is 0 bytes in the fake set, and zero entries are skipped.
        #expect(Fake.cacheSizes["cargo"] == 0)
        #expect(items["cargo"] == nil)
        // Generic per-app caches churn with what happens to be on disk: not tracked.
        #expect(items.keys.first { $0.hasPrefix("generic:") } == nil)
        // Only catalog ids and worktree paths appear.
        let catalogIDs = Set(CacheCatalog.definitions.map(\.id))
        let worktreePaths = Set(worktrees.filter { !$0.isMain }.map(\.path))
        #expect(items.keys.allSatisfy { catalogIDs.contains($0) || worktreePaths.contains($0) })
        // Each linked worktree path, by size; the main checkout is never a trend.
        for worktree in worktrees where !worktree.isMain && worktree.sizeBytes > 0 {
            #expect(items[worktree.path] == worktree.sizeBytes)
        }
        #expect(items.keys.allSatisfy { !$0.hasSuffix("acme-monorepo") })
        #expect(items.values.allSatisfy { $0 > 0 })
    }

    @Test("settings carry the interval and survive an older settings blob")
    func settingsCarryTheInterval() throws {
        // Round-trip through the persisted JSON.
        var settings = AppSettings.default
        settings.sampleInterval = .off
        let data = try JSONEncoder.settingsEncoding.encode(settings)
        #expect(String(data: data, encoding: .utf8)?.contains(#""sampleInterval":"off""#) == true)
        #expect(try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: data).sampleInterval == .off)

        // A blob written before the key existed keeps its own values and defaults the rest,
        // instead of the whole file being discarded.
        let legacy = #"{"alertThresholdBytes":5000000000,"staleDays":21,"scanRoots":["~/repos"],"pollIntervalSeconds":90}"#
        let decoded = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: Data(legacy.utf8))
        #expect(decoded.alertThresholdBytes == 5_000_000_000)
        #expect(decoded.staleDays == 21)
        #expect(decoded.scanRoots == ["~/repos"])
        #expect(decoded.pollIntervalSeconds == 90)
        #expect(decoded.sampleInterval == .default)
        #expect(decoded.preferTrashOverCommands == AppSettings.default.preferTrashOverCommands)
    }

    @Test("--samples and --sample-now parse as headless actions")
    func cliParsing() {
        #expect(CLI.parse(["StorageWatch", "--samples"]) == [.samples])
        #expect(CLI.parse(["StorageWatch", "--sample-now"]) == [.sampleNow])
        #expect(CLI.usage.contains("--samples"))
        #expect(CLI.usage.contains("--sample-now"))
    }
}

/// The History tab's trend view-model: normalisation, axis labels, the threshold decision
/// and the points→path mapping. Pure arithmetic — no window, no samples on disk.
struct TrendSeriesTests {
    private let gb: Int64 = 1_000_000_000
    private let mb: Int64 = 1_000_000
    private let threshold: Int64 = 20 * 1_000_000_000
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private let day: TimeInterval = 86_400

    private func sample(_ daysAgo: Double, _ free: Int64) -> SampleRecord {
        SampleRecord(t: start.addingTimeInterval(-daysAgo * day), free: free, items: [:])
    }

    @Test("points map to the time span and the value range in unit space")
    func pointMapping() {
        let samples = [sample(20, 30 * gb), sample(10, 44 * gb), sample(0, 12 * gb)]
        let chart = TrendSeries.chart(from: samples, thresholdBytes: threshold)
        #expect(chart.count == 3)
        #expect(chart.minBytes == 12 * gb)
        #expect(chart.maxBytes == 44 * gb)

        // Oldest first, x running 0...1 across the span.
        #expect(chart.points.map(\.bytes) == [30 * gb, 44 * gb, 12 * gb])
        #expect(chart.points.map(\.x) == [0, 0.5, 1])
        // y is the value between min and max, 1 at the top (most free).
        #expect(chart.points.map(\.y) == [0.5625, 1, 0])

        // A flat series centres instead of collapsing onto the floor.
        let flat = TrendSeries.chart(from: [sample(10, 30 * gb), sample(0, 30 * gb)], thresholdBytes: threshold)
        #expect(flat.points.map(\.y) == [0.5, 0.5])
        // One sample has no line to draw, and sits in the middle of the span.
        let single = TrendSeries.chart(from: [sample(0, 30 * gb)], thresholdBytes: threshold)
        #expect(single.hasLine == false)
        #expect(single.points.first?.x == 0.5)
        #expect(TrendSeries.chart(from: [], thresholdBytes: threshold).isEmpty)
        #expect(TrendSeries.chart(from: [], thresholdBytes: threshold).axisStamp == nil)
    }

    @Test("free space at or below the alert threshold is the vermilion case")
    func thresholdColouring() {
        let samples = [sample(30, 40 * gb), sample(20, 30 * gb), sample(10, 19_999 * mb), sample(0, 6 * gb)]
        let chart = TrendSeries.chart(from: samples, thresholdBytes: threshold)
        // At the threshold counts as below; above it does not.
        #expect(chart.points.map(\.belowThreshold) == [false, false, true, true])
        #expect(chart.dipsBelowThreshold)
        // A healthy line never takes the accent.
        #expect(!TrendSeries.chart(from: [sample(1, 40 * gb), sample(0, 30 * gb)], thresholdBytes: threshold).dipsBelowThreshold)
        // No threshold configured (0) means nothing is ever "below".
        #expect(TrendSeries.chart(from: samples, thresholdBytes: 0).points.allSatisfy { !$0.belowThreshold })

        // Segments inherit the decision: a stroke is vermilion if either end is below.
        let box = CGSize(width: 300, height: 100)
        let segments = chart.segments(in: box)
        #expect(segments.count == 3)
        #expect(segments.map(\.alert) == [false, true, true])
        // And they join up: each stroke starts where the previous one ended.
        for index in 1..<segments.count {
            #expect(segments[index].from == segments[index - 1].to)
        }
    }

    @Test("unit points scale into the plot box, most free space at the top")
    func pathMapping() {
        let chart = TrendSeries.chart(from: [sample(10, 30 * gb), sample(0, 10 * gb)], thresholdBytes: threshold)
        let box = CGSize(width: 200, height: 80)
        #expect(chart.coordinates(in: box) == [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 80)])
        #expect(chart.segments(in: box).first == TrendSegment(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 200, y: 80), alert: true))
        // A zero-sized box draws nothing rather than NaNs.
        #expect(chart.coordinates(in: CGSize(width: 0, height: 40)).isEmpty)
        #expect(chart.segments(in: CGSize(width: 0, height: 40)).isEmpty)

        // The threshold rule only appears when the threshold is inside the plotted range.
        #expect(chart.thresholdY(in: box) == 40)
        let healthy = TrendSeries.chart(from: [sample(1, 40 * gb), sample(0, 30 * gb)], thresholdBytes: threshold)
        #expect(healthy.thresholdY(in: box) == nil)
    }

    @Test("the axis labels are the ledger's own stamps and size column")
    func axisLabels() {
        let chart = TrendSeries.chart(from: [sample(60, 46 * gb), sample(3, 11_400 * mb), sample(0, 6_100 * mb)], thresholdBytes: threshold)
        // Monospace, tabular, right-aligned in the ledger's 8-character size column.
        #expect(chart.maxLabel == " 46.0 GB")
        #expect(chart.minLabel == "  6.1 GB")
        #expect(chart.maxLabel.count == 8)
        // The date axis prints the span it covers.
        #expect(chart.startStamp == Ledger.dayStamp(start.addingTimeInterval(-60 * day)))
        #expect(chart.endStamp == Ledger.dayStamp(start))
        #expect(chart.axisStamp == "\(chart.startStamp!) ···· \(chart.endStamp!)")

        // Two samples on the same day print one stamp, not a zero-width range.
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: start)!
        let sameDay = TrendSeries.chart(
            from: [
                SampleRecord(t: noon.addingTimeInterval(-3_600), free: 30 * gb, items: [:]),
                SampleRecord(t: noon, free: 20 * gb, items: [:]),
            ],
            thresholdBytes: threshold
        )
        #expect(sameDay.axisStamp == sameDay.startStamp)
    }

    @Test("samples that are not separated in time are not plotted")
    func duplicateStamps() {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let chart = TrendSeries.chart(
            from: [
                SampleRecord(t: at, free: 30 * gb, items: [:]),
                SampleRecord(t: at, free: 29 * gb, items: [:]),
                SampleRecord(t: at.addingTimeInterval(-3_600), free: 28 * gb, items: [:]),
            ],
            thresholdBytes: threshold
        )
        // The two identical stamps collapse to one point, so the line stays a function.
        #expect(chart.count == 2)
        #expect(chart.points.map(\.bytes) == [28 * gb, 30 * gb])
    }
}
