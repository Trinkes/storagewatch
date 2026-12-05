import AppKit
import Foundation

// MARK: - Menu-bar disk gauge
//
// Every menu-bar style says the same two things: how full the volume is, and how much
// pressure that means. Every decision behind those two channels is a pure function here —
// the tier, the fill mapping and the strings — so they are unit-testable without a status
// item, and `AppDelegate` only pushes values at the button.
//
// The default style, `Bar`, is the classic RAM monitor: a slim 18 × 6 pt horizontal track
// filled from the left with the used share, next to the free-space figure in whole gigabytes
// (` 41 GB`). Only the fill carries the tier's colour: the track stays neutral ink and the
// digits stay the menu bar's own label colour, so the title reads the same on a light bar, a
// dark bar and a blue wallpaper. The cylinder that replaced the ring — a 16 pt hard-drive
// silhouette that fills from the bottom like a fuel tank — is still there as the `Disk`
// style. Where a glyph carries no digits, the exact figures live in the two places it cannot
// reach: the tooltip and the first line of the dropdown, which every style shares.

/// Pressure tier of the gauge — a pure function of free bytes, total bytes and the alert
/// threshold (see `MenuBarGauge.tier`).
enum GaugeTier: Sendable, Equatable {
    /// Room to spare.
    case calm
    /// Filling up.
    case busy
    /// Running out.
    case alert

    /// The fill colour — and the outline colour at the two pressure tiers.
    ///
    /// Amber is a deliberate menu-bar-only exception to the theme's one-accent rule
    /// (DESIGN.md): the glyph has no weight or opacity to fall back on at 16 pt, so the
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
    // at the backing scale (2x on Retina). Inside that box sits the drive: wider than
    // tall, like the front bezel of a 3.5" disk. `driveRect` is the *external* silhouette —
    // 15 × 11 pt with half a point of air on every side — and the stroke is laid on a
    // centreline inset from it, so the hairline can never bleed past the box. That
    // centreline (`pathRect`) is the tank: the same path is stroked as the outline and used
    // as the clip for the fill, so the two share one corner radius and meet without a seam.

    /// Side of the glyph, in points.
    static let side: CGFloat = 16
    /// Width of the drive silhouette, in points (outline included).
    static let driveWidth: CGFloat = 15
    /// Height of the drive silhouette, in points (outline included).
    static let driveHeight: CGFloat = 11
    /// Corner radius of the silhouette, measured on its outer edge.
    static let corner: CGFloat = 2.5
    /// Hairline weight of the silhouette.
    static let outlineWidth: CGFloat = 1.2
    /// Stroke weight of the platter slot.
    static let slotWidth: CGFloat = 1
    /// Where the platter slot sits, measured up from the floor of the tank — the line
    /// between the top third of the drive and the rest of it.
    static let slotHeight: CGFloat = 2.0 / 3.0
    /// How far the slot is pulled in from each side, so it never reaches the rounded corners.
    static let slotInset: CGFloat = 1.5
    /// How far the fill is held back from the slot line, on both sides. The gap is what
    /// keeps the slot readable when the tank is full: the ink stops short of it instead of
    /// drowning it.
    static let slotClearance: CGFloat = 0.5
    /// The shortest fill that gets drawn at all. A disk that is not empty must not read as
    /// empty, so any non-zero share renders at least this tall; zero stays exactly empty.
    static let minFillHeight: CGFloat = 2
    /// A full circle, in degrees — the unit the ring gauge used, kept as the canonical
    /// share→angle mapping (see `arcDegrees`).
    static let fullSweep: Double = 360

    /// The external silhouette — the whole volume — centred in the glyph box.
    static func driveRect(in bounds: NSRect) -> NSRect {
        NSRect(
            x: bounds.midX - driveWidth / 2,
            y: bounds.midY - driveHeight / 2,
            width: driveWidth,
            height: driveHeight
        )
    }

    /// The centreline the outline is stroked on: the silhouette inset by half the hairline,
    /// so the stroke lands inside the silhouette instead of hanging over the box. It is
    /// also the tank the fill is clipped to.
    static func pathRect(in bounds: NSRect) -> NSRect {
        driveRect(in: bounds).insetBy(dx: outlineWidth / 2, dy: outlineWidth / 2)
    }

    /// The silhouette, as the one path that is both stroked and used as the fill's clip.
    static func silhouette(in bounds: NSRect) -> NSBezierPath {
        NSBezierPath(roundedRect: pathRect(in: bounds), xRadius: pathCorner, yRadius: pathCorner)
    }

    /// Corner radius of the stroked centreline — the radius the fill is clipped to as well.
    static var pathCorner: CGFloat { corner - outlineWidth / 2 }

    /// The height of the platter slot's clearance band: the line plus the gap on each side,
    /// which is the strip the fill is not allowed to cover.
    static var slotBand: CGFloat { slotWidth + slotClearance * 2 }

    /// The slot's height above the floor of the glyph box.
    static func slotY(in bounds: NSRect) -> CGFloat {
        let tank = pathRect(in: bounds)
        return tank.minY + tank.height * slotHeight
    }

    /// How tall the fill is, in points: the used share of the tank, floored at
    /// `minFillHeight` so a barely-used disk still shows ink, and capped at the tank.
    /// A zero (or unrepresentable) share draws nothing at all.
    static func fillHeight(in bounds: NSRect, fraction: Double) -> CGFloat {
        let share = fillFraction(usedFraction: fraction)
        guard share > 0 else { return 0 }
        let tank = pathRect(in: bounds)
        return min(max(tank.height * CGFloat(share), minFillHeight), tank.height)
    }

    // MARK: Bar geometry
    //
    // The `Bar` style is the classic RAM monitor: a horizontal track with the used share
    // filled from the left, plus the free-space figure next to it. The box is 18 × 6 pt —
    // deliberately slim: the digits beside it carry the precision, so the meter only has to
    // read as a proportion at a glance, and every point of width it saves is a point the
    // status item does not spend. The hairline is stroked on a centreline inset from the box,
    // so (exactly like the cylinder) the inked shape never reaches the edge of the glyph; the
    // fill is inset to that same centreline and the track is stroked on top of it, so the
    // hairline always reads as the whole capacity even when the bar is full.

    /// Width of the bar glyph, in points.
    static let barWidth: CGFloat = 18
    /// Height of the bar glyph, in points.
    static let barHeight: CGFloat = 6
    /// Hairline weight of the track.
    static let barLineWidth: CGFloat = 1
    /// Air left between the box and the track's outer edge, so the stroke cannot clip.
    static let barAir: CGFloat = 0.5
    /// Corner radius of the track, measured on its outer edge.
    static let barCorner: CGFloat = 2
    /// How far the fill is held inside the box on every side. It lands on the hairline's
    /// centreline — the track is drawn after the fill, so the stroke covers the overlap and
    /// the ink never squares off the ends.
    static let barFillInset: CGFloat = 1
    /// Corner radius of the fill. Smaller than the track's, because it sits inside it: the
    /// two nest instead of fighting.
    static let barFillCorner: CGFloat = 1
    /// The shortest fill that gets drawn at all — the same rule as the cylinder's
    /// `minFillHeight`, on the horizontal axis: a disk that is not empty must not read as
    /// empty, so any non-zero share renders at least this wide. Zero stays exactly empty.
    /// Slimmer than the cylinder's 2 pt, because the whole glyph is slimmer.
    static let barMinFillWidth: CGFloat = 1.5

    /// The centreline the track is stroked on.
    static func barTrackRect(in bounds: NSRect) -> NSRect {
        bounds.insetBy(dx: barAir + barLineWidth / 2, dy: barAir + barLineWidth / 2)
    }

    /// Corner radius of the stroked centreline.
    static var barPathCorner: CGFloat { barCorner - barLineWidth / 2 }

    /// The rounded track itself — the whole capacity, as one stroked path.
    static func barTrack(in bounds: NSRect) -> NSBezierPath {
        NSBezierPath(roundedRect: barTrackRect(in: bounds), xRadius: barPathCorner, yRadius: barPathCorner)
    }

    /// The box the fill grows inside: the glyph inset on every side, so the ink stops at the
    /// hairline's centreline and the track is stroked over the seam.
    static func barFillRect(in bounds: NSRect) -> NSRect {
        bounds.insetBy(dx: barFillInset, dy: barFillInset)
    }

    /// How wide the fill is, in points: the used share of the interior, floored at
    /// `barMinFillWidth` so a barely-used disk still shows a nub, and capped at the
    /// interior. A zero (or unrepresentable) share draws nothing at all.
    static func barFillWidth(in bounds: NSRect, fraction: Double) -> CGFloat {
        let share = fillFraction(usedFraction: fraction)
        guard share > 0 else { return 0 }
        let interior = barFillRect(in: bounds)
        return min(max(interior.width * CGFloat(share), barMinFillWidth), interior.width)
    }

    // MARK: Colours

    /// The middle tier: ochre amber, dark enough to hold AA on a light menu bar and lifted
    /// one step for a dark one — the same treatment vermilion gets in `Ledger.accentNS`.
    static let amberNS = NSColor.ledgerDynamic(light: 0x996000, dark: 0xE0A24A)

    /// The unfilled gauge: ink at 55 %, which reads as menu-bar gray on either appearance
    /// without pretending the bar is warm paper. The silhouette and the platter slot use it
    /// while there is room on the disk; under pressure they take the tier's own hue.
    static let trackNS = NSColor.ledgerDynamic(light: 0x201A14, dark: 0xEDE6D8, alpha: 0.55)

    /// The outline colour for a tier: secondary ink when there is room, the tier's own
    /// colour once it does not — so the whole glyph shifts hue, not just the fill.
    static func outlineColor(for tier: GaugeTier) -> NSColor {
        switch tier {
        case .calm: trackNS
        case .busy, .alert: tier.arcColor
        }
    }

    /// The bar's track: secondary ink at every tier, with no tier argument to ignore.
    ///
    /// The pressure signal is the fill's hue alone. A track that took the tier's colour would
    /// put two competing hues on a colourful wallpaper and make the hairline — the one thing
    /// that says how much capacity is left — disappear into the alert tint.
    static var barTrackColor: NSColor { trackNS }

    /// The bar's digits: the menu bar's own label colour at every tier, again with no tier
    /// argument to ignore. The text has to stay legible on a light bar, a dark bar and a
    /// saturated wallpaper alike, and label colour is the one ink that is guaranteed to; the
    /// fill is already carrying the pressure.
    static var barTitleColor: NSColor { NSColor.labelColor }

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
    /// (the 90 % rule may still put the glyph in alert), one byte less does.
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

    /// The height of the fill as a share of the interior: 0 → an empty outline, 1 → a full
    /// tank, monotonic between, anything unrepresentable clamped to the ends.
    static func fillFraction(usedFraction: Double) -> Double {
        guard usedFraction.isFinite else { return 0 }
        return min(max(usedFraction, 0), 1)
    }

    /// The fill as an angle: 0 % → 0°, 100 % → a full circle. The cylinder fills by height,
    /// but this stays the canonical fraction→share mapping — the ring's unit — and it is
    /// what the accessibility description quotes, so the glyph can never announce a
    /// percentage it does not draw.
    static func arcDegrees(usedFraction: Double) -> Double {
        fillFraction(usedFraction: usedFraction) * fullSweep
    }

    // MARK: - Strings

    /// `91%` — the `Percent` title.
    static func percentTitle(free: Int64, total: Int64) -> String {
        "\(usedPercent(free: free, total: total))%"
    }

    /// `41 GB` — the free-space figure the `Bar` style prints: whole gigabytes, no decimals
    /// and no "free" word. The bar is a glance, not a readout; the exact figure stays in the
    /// tooltip and the dropdown. The figure is floored, never rounded up, so the menu bar can
    /// never overstate the room left.
    static func barFigure(free: Int64) -> String {
        ByteFormat.wholeString(free)
    }

    /// ` 41 GB` — the figure beside the glyph, with the gap that separates the two: the status
    /// item draws image and title flush against each other, so the space is the only air the
    /// composition gets. The bar carries the used share, so the digits carry what the bar
    /// cannot: how much room is left.
    static func barText(free: Int64) -> String {
        " " + barFigure(free: free)
    }

    /// The figures the glyph cannot carry: `91% used` beside `41.5 GB free`.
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
    ///
    /// `Bar` also carries the free-space figure, so for that style the figure is part of the
    /// signature: a poll that changes what the title says is a meaningful change. It is the
    /// figure the title actually prints — whole gigabytes — so a poll that moves the needle
    /// inside one gigabyte leaves the item alone.
    static func signature(style: MenuBarStyle, tier: GaugeTier, percent: Int, freeText: String = "") -> String {
        var parts = [style.rawValue, tier.label, String(percent)]
        if style == .bar { parts.append(freeText) }
        return parts.joined(separator: "-")
    }

    // MARK: - Drawing

    /// The glyph: a hairline drive silhouette with the used capacity filled from the
    /// bottom, in the tier's colour. Not a template image — the colour is half the message.
    ///
    /// The handler runs each time the item draws, inside the button's appearance, which is
    /// what lets the dynamic inks follow a light or dark menu bar.
    static func image(fraction: Double, tier: GaugeTier) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            draw(in: bounds, fraction: fraction, tier: tier)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Disk usage cylinder, \(Int((arcDegrees(usedFraction: fraction) / fullSweep * 100).rounded()))% used (\(tier.label))"
        return image
    }

    /// The bar glyph: a hairline track with the used capacity filled from the left in the
    /// tier's colour, on a track that stays secondary ink whatever the tier — the fill is the
    /// only hue-carrying part of the glyph. Not a template image: the colour is half the message.
    static func barImage(fraction: Double, tier: GaugeTier) -> NSImage {
        let image = NSImage(size: NSSize(width: barWidth, height: barHeight), flipped: false) { bounds in
            drawBar(in: bounds, fraction: fraction, tier: tier)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Disk usage bar, \(Int((arcDegrees(usedFraction: fraction) / fullSweep * 100).rounded()))% used (\(tier.label))"
        return image
    }

    /// The bar style's title: the glyph plus ` 41 GB` in the menu font, the digits in the
    /// menu bar's own label colour at every tier — only the fill moves hue, so the text never
    /// has to fight a wallpaper.
    static func barTitle(free: Int64) -> NSAttributedString {
        attributedTitle(barText(free: free), color: barTitleColor)
    }

    /// How wide the whole `Bar` title is, in points: the glyph plus the digits beside it, in
    /// the menu font. The status item adds its own padding on top of this.
    static func barTitleWidth(free: Int64) -> CGFloat {
        barWidth + NSAttributedString(string: barText(free: free), attributes: [
            .font: menuFont,
        ]).size().width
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
        let tank = pathRect(in: bounds)
        let silhouette = self.silhouette(in: bounds)
        silhouette.lineWidth = outlineWidth
        let stroke = outlineColor(for: tier)
        let slot = slotY(in: bounds)

        // The fill goes down first, so the hairline and the slot always read on top of it.
        // It is a plain rect clipped to the silhouette itself — one shared corner radius,
        // so the ink meets the outline with no second border and no notched corners. The
        // slot's clearance band is punched out of that clip (even-odd), which is what lets
        // the slot survive a full tank: the ink stops short of it instead of drowning it.
        let fill = fillHeight(in: bounds, fraction: fraction)
        if fill > 0 {
            NSGraphicsContext.saveGraphicsState()
            let clip = self.silhouette(in: bounds)
            clip.appendRect(NSRect(
                x: tank.minX - 1,
                y: slot - slotBand / 2,
                width: tank.width + 2,
                height: slotBand
            ))
            clip.windingRule = .evenOdd
            clip.addClip()
            tier.arcColor.setFill()
            NSBezierPath(rect: NSRect(
                x: tank.minX,
                y: tank.minY,
                width: tank.width,
                height: fill
            )).fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        stroke.setStroke()
        silhouette.stroke()

        // The platter slot: drawn last, on top of the fill, in the outline's own stroke —
        // the classic drive detail, and the cue that keeps a full tank reading as a disk.
        let line = NSBezierPath()
        line.move(to: NSPoint(x: tank.minX + slotInset, y: slot))
        line.line(to: NSPoint(x: tank.maxX - slotInset, y: slot))
        line.lineWidth = slotWidth
        stroke.setStroke()
        line.stroke()
    }

    /// The bar: the track is drawn last so its hairline reads on top of the ink, and the
    /// fill is a plain rounded rect inset inside it — no clip, no second border, and no
    /// chance of the ink squaring off the track's corners. Only the fill takes the tier's
    /// colour; the hairline is the neutral track at every tier.
    private static func drawBar(in bounds: NSRect, fraction: Double, tier: GaugeTier) {
        let fill = barFillWidth(in: bounds, fraction: fraction)
        if fill > 0 {
            let interior = barFillRect(in: bounds)
            let rect = NSRect(x: interior.minX, y: interior.minY, width: fill, height: interior.height)
            // A 1.5 pt nub in a 4 pt band is rounder than it is wide; clamping the radius to
            // half the shorter side keeps it a pill instead of a broken shape.
            let radius = min(barFillCorner, rect.width / 2, rect.height / 2)
            tier.arcColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }

        let track = barTrack(in: bounds)
        track.lineWidth = barLineWidth
        barTrackColor.setStroke()
        track.stroke()
    }
}
