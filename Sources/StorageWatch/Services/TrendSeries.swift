import Foundation

/// View-model for the History tab's TREND section: `SampleRecord`s → the line the page
/// draws and the labels beside it.
///
/// Pure mapping with no SwiftUI state, in the same shape as `HistoryLedger`: the
/// normalisation, the axis stamps and the below-threshold decision are all computed here so
/// they can be unit-tested without a window. The view only scales unit coordinates into its
/// own box and strokes them.
enum TrendSeries {
    /// Builds the chart for the free-space line. Samples are re-ordered oldest first, and
    /// samples that are not separated in time are dropped — a vertical line is not a trend.
    static func chart(from samples: [SampleRecord], thresholdBytes: Int64) -> TrendChart {
        let ordered = samples.sorted { $0.t < $1.t }
        let points = ordered.enumerated().compactMap { index, sample -> TrendPoint? in
            // Identical stamps would all land on x = 0; keep the first of each run.
            if index > 0, sample.t == ordered[index - 1].t { return nil }
            return TrendPoint(
                date: sample.t,
                bytes: sample.free,
                belowThreshold: belowThreshold(sample.free, threshold: thresholdBytes)
            )
        }
        let values = points.map(\.bytes)
        let minBytes = values.min() ?? 0
        let maxBytes = values.max() ?? 0
        // Points are already in time order, so the first and last bound the axis.
        let start = points.first?.date
        let end = points.last?.date
        let seconds: TimeInterval
        if let start, let end {
            seconds = max(0, end.timeIntervalSince(start))
        } else {
            seconds = 0
        }
        let origin = start ?? Date()

        let placed = points.map { point in
            TrendPoint(
                date: point.date,
                bytes: point.bytes,
                x: normalise(point.date.timeIntervalSince(origin), seconds),
                y: normalise(Double(point.bytes - minBytes), Double(maxBytes - minBytes)),
                belowThreshold: point.belowThreshold
            )
        }
        return TrendChart(
            points: placed,
            minBytes: minBytes,
            maxBytes: maxBytes,
            thresholdBytes: thresholdBytes,
            startStamp: start.map { Ledger.dayStamp($0) },
            endStamp: end.map { Ledger.dayStamp($0) }
        )
    }

    /// The colour decision, made once: free space at or below the alert threshold is the
    /// only thing on this page that earns vermilion.
    static func belowThreshold(_ bytes: Int64, threshold: Int64) -> Bool {
        threshold > 0 && bytes <= threshold
    }

    /// `value / span` clamped to 0...1, with a flat series centred instead of collapsed.
    private static func normalise(_ value: Double, _ span: Double) -> Double {
        guard value.isFinite else { return 0 }
        guard span > 0 else { return 0.5 }
        return min(max(value / span, 0), 1)
    }
}

/// One plotted sample, in unit space: `x` runs 0...1 across the time span, `y` runs
/// 0...1 from the smallest to the largest value (1 = most free space, i.e. the top).
struct TrendPoint: Sendable, Equatable {
    let date: Date
    let bytes: Int64
    var x: Double = 0
    var y: Double = 0
    let belowThreshold: Bool
}

/// One stroke of the trend line: two neighbouring points, and whether either end sits at
/// or below the alert threshold — the only thing on this page that earns vermilion.
struct TrendSegment: Sendable, Equatable {
    let from: CGPoint
    let to: CGPoint
    let alert: Bool
}

/// The whole free-space line, plus the four labels the ledger prints around it.
struct TrendChart: Sendable, Equatable {
    let points: [TrendPoint]
    let minBytes: Int64
    let maxBytes: Int64
    let thresholdBytes: Int64
    let startStamp: String?
    let endStamp: String?

    var isEmpty: Bool { points.isEmpty }
    var count: Int { points.count }

    /// A single sample cannot be a line — the view prints the empty state instead.
    var hasLine: Bool { points.count >= 2 }

    /// True when any part of the line belongs in vermilion.
    var dipsBelowThreshold: Bool { points.contains(where: \.belowThreshold) }

    /// `min` and `max` in the ledger's 8-character size column.
    var minLabel: String { Ledger.size(minBytes) }
    var maxLabel: String { Ledger.size(maxBytes) }

    /// `2026-10-05 ···· 2026-12-04`, the date axis.
    var axisStamp: String? {
        guard let startStamp, let endStamp else { return nil }
        return startStamp == endStamp ? startStamp : "\(startStamp) ···· \(endStamp)"
    }

    /// Unit points scaled into `size`, y flipped so more free space sits higher.
    func coordinates(in size: CGSize) -> [CGPoint] {
        guard size.width > 0, size.height > 0 else { return [] }
        return points.map { point in
            CGPoint(
                x: point.x * size.width,
                y: (1 - point.y) * size.height
            )
        }
    }

    /// The line as one stroke per neighbouring pair, each carrying its own colour decision.
    /// This is the points→path mapping the view strokes; keeping it here makes it testable
    /// without a window.
    func segments(in size: CGSize) -> [TrendSegment] {
        let marks = coordinates(in: size)
        guard marks.count >= 2, marks.count == points.count else { return [] }
        var out: [TrendSegment] = []
        out.reserveCapacity(marks.count - 1)
        for index in 1..<marks.count {
            out.append(
                TrendSegment(
                    from: marks[index - 1],
                    to: marks[index],
                    alert: points[index - 1].belowThreshold || points[index].belowThreshold
                )
            )
        }
        return out
    }

    /// Height of the threshold rule inside `size`, or nil when the threshold is outside the
    /// plotted range (then there is nothing to mark).
    func thresholdY(in size: CGSize) -> CGFloat? {
        guard maxBytes > minBytes, thresholdBytes > 0,
              thresholdBytes > minBytes, thresholdBytes < maxBytes
        else { return nil }
        let unit = Double(thresholdBytes - minBytes) / Double(maxBytes - minBytes)
        return (1 - CGFloat(unit)) * size.height
    }
}
