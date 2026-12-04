import AppKit
import Foundation

// MARK: - Menu-bar ring gauge
//
// The menu-bar item is one 16 pt glyph carrying two channels: the arc is used capacity,
// the colour is pressure. Every decision behind those channels is a pure function here —
// the tier, the angle mapping and the strings — so they are unit-testable without a status
// item, and `AppDelegate` only pushes values at the button.
//
// The wide text title ("39.5 GB free") is gone, so the exact figures move to the two
// places a glyph cannot reach: the tooltip and the first line of the dropdown.

/// Pressure tier of the gauge — a pure function of free bytes, total bytes and the alert
/// threshold (see `MenuBarGauge.tier`).
enum GaugeTier: Sendable, Equatable {
    /// Room to spare.
    case calm
    /// Filling up.
    case busy
    /// Running out.
    case alert

    /// The arc colour.
    ///
    /// Amber is a deliberate menu-bar-only exception to the theme's one-accent rule
    /// (DESIGN.md): the ring has no weight or opacity to fall back on at 16 pt, so the
    /// middle tier needs a second hue to be readable at a glance. Inside the window the
    /// rule still holds — vermilion is the only colour the ledger uses.
    var arcColor: NSColor {
        switch self {
        case .calm: Ledger.inkNS
        case .busy: MenuBarGauge.amberNS
        case .alert: Ledger.accentNS
        }
    }

    /// Short stamp for the accessibility text and the signature.
    var label: String {
        switch self {
        case .calm: "ok"
        case .busy: "busy"
        case .alert: "alert"
        }
    }
}

enum MenuBarGauge {
    // MARK: Geometry
    //
    // The status bar is ~22 pt tall, so the glyph is 16 pt square and the system draws it
    // at the backing scale (2x on Retina). Both ring and arc sit on the same radius:
    // 6.5 pt + half the 2 pt stroke = 7.5 pt, leaving half a point of air inside the box.

    /// Side of the glyph, in points.
    static let side: CGFloat = 16
    /// Radius shared by the track and the arc, in points.
    static let radius: CGFloat = 6.5
    /// Hairline weight of the background ring.
    static let trackWidth: CGFloat = 1.5
    /// Stroke weight of the used-capacity arc.
    static let arcWidth: CGFloat = 2
    /// A full ring, in degrees.
    static let fullSweep: Double = 360

    // MARK: Colours

    /// The middle tier: ochre amber, dark enough to hold AA on a light menu bar and lifted
    /// one step for a dark one — the same treatment vermilion gets in `Ledger.accentNS`.
    static let amberNS = NSColor.ledgerDynamic(light: 0x996000, dark: 0xE0A24A)

    /// The unfilled part of the ring: ink at 35 %, which reads as menu-bar gray on either
    /// appearance without pretending the bar is warm paper.
    static let trackNS = NSColor.ledgerDynamic(light: 0x201A14, dark: 0xEDE6D8, alpha: 0.35)

    // MARK: Thresholds

    /// Used capacity at or above which the gauge turns amber.
    static let busyPercent = 75
    /// Used capacity at or above which the gauge is in alert whatever the threshold says.
    static let alertPercent = 90

    // MARK: - Numbers

    /// Used share of the volume, clamped to 0...1. Zero when the total is unknown.
    static func usedFraction(free: Int64, total: Int64) -> Double {
        guard total > 0 else { return 0 }
        return min(max(Double(total - max(0, free)) / Double(total), 0), 1)
    }

    /// Used capacity as a whole percent, rounded — the figure in the tooltip, the `Percent`
    /// title, and the value a redraw is gated on.
    static func usedPercent(free: Int64, total: Int64) -> Int {
        Int((usedFraction(free: free, total: total) * 100).rounded())
    }

    /// True when free space has fallen under the alert threshold. Strict, so the boundary
    /// is one byte wide: sitting exactly on the threshold does not fire *this* condition
    /// (the 90 % rule may still put the ring in alert), one byte less does.
    static func belowThreshold(free: Int64, thresholdBytes: Int64) -> Bool {
        thresholdBytes > 0 && free < thresholdBytes
    }

    /// `used / total >= percent / 100`, in integer space so a boundary is a boundary and
    /// not a floating-point coin flip.
    static func usedAtLeast(_ percent: Int, free: Int64, total: Int64) -> Bool {
        guard total > 0 else { return false }
        let used = max(0, total - free)
        return used * 100 >= Int64(percent) * total
    }

    /// The colour decision: ink below 75 % used, amber from 75 % to below 90 %, vermilion
    /// from 90 % used **or** below the alert threshold — whichever condition is worse wins.
    static func tier(free: Int64, total: Int64, thresholdBytes: Int64) -> GaugeTier {
        if belowThreshold(free: free, thresholdBytes: thresholdBytes)
            || usedAtLeast(alertPercent, free: free, total: total) {
            return .alert
        }
        if usedAtLeast(busyPercent, free: free, total: total) { return .busy }
        return .calm
    }

    /// Arc sweep for a used fraction: 0 % → 0°, 100 % → a full ring, monotonic between,
    /// anything unrepresentable clamped to the ends.
    static func arcDegrees(usedFraction: Double) -> Double {
        guard usedFraction.isFinite else { return 0 }
        return min(max(usedFraction, 0), 1) * fullSweep
    }

    // MARK: - Strings

    /// `91%` — the `Percent` title.
    static func percentTitle(free: Int64, total: Int64) -> String {
        "\(usedPercent(free: free, total: total))%"
    }

    /// The figures the glyph cannot carry: `39.5 GB free · 91% used`.
    static func numbers(free: Int64, total: Int64) -> String {
        "\(ByteFormat.string(free)) free · \(usedPercent(free: free, total: total))% used"
    }

    /// Hover text: the exact figures plus what the click does.
    static func tooltip(free: Int64, total: Int64) -> String {
        "\(numbers(free: free, total: total)) · click for StorageWatch"
    }

    /// The dropdown's first line — free / total / used %, so dropping the wide text loses
    /// nothing: `39.5 GB free of 494.0 GB · 92% used`.
    static func menuLine(free: Int64, total: Int64) -> String {
        "\(ByteFormat.string(free)) free of \(ByteFormat.string(total)) · \(usedPercent(free: free, total: total))% used"
    }

    /// The redraw gate. Two states with the same signature look identical, so the status
    /// item is only touched when the style, the tier or the rounded percent moves — which
    /// is what keeps a 60 s poll from flickering the glyph.
    static func signature(style: MenuBarStyle, tier: GaugeTier, percent: Int) -> String {
        "\(style.rawValue)-\(tier.label)-\(percent)"
    }

    // MARK: - Drawing

    /// The glyph: a hairline ring plus the used arc, clockwise from 12 o'clock, stroked in
    /// the tier's colour. Not a template image — the colour is half the message.
    ///
    /// The handler runs each time the item draws, inside the button's appearance, which is
    /// what lets the dynamic inks follow a light or dark menu bar.
    static func image(fraction: Double, tier: GaugeTier) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            draw(in: bounds, fraction: fraction, tier: tier)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Disk usage ring, \(Int((arcDegrees(usedFraction: fraction) / fullSweep * 100).rounded()))% used (\(tier.label))"
        return image
    }

    /// Monospaced menu-bar title in a tier colour, for the `Percent` style.
    static func attributedTitle(_ text: String, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: menuFont,
            .foregroundColor: color,
        ])
    }

    /// The face the menu-bar item has always used.
    static var menuFont: NSFont {
        NSFont.monospacedSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    }

    private static func draw(in bounds: NSRect, fraction: Double, tier: GaugeTier) {
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let circle = NSRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )

        // Background ring: the whole capacity, so the arc reads as a share of it.
        let track = NSBezierPath(ovalIn: circle)
        track.lineWidth = trackWidth
        trackNS.setStroke()
        track.stroke()

        let sweep = arcDegrees(usedFraction: fraction)
        guard sweep > 0 else { return }
        let arc = NSBezierPath()
        // AppKit angles run counter-clockwise from 3 o'clock, so 12 o'clock is 90° and
        // "clockwise from the top" counts down from there.
        arc.appendArc(
            withCenter: center,
            radius: radius,
            startAngle: 90,
            endAngle: 90 - sweep,
            clockwise: true
        )
        arc.lineWidth = arcWidth
        arc.lineCapStyle = .round
        tier.arcColor.setStroke()
        arc.stroke()
    }
}
