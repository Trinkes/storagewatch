import AppKit
import CoreText
import Foundation

// MARK: - Menu-bar disk gauge
//
// Every menu-bar style says the same two things: how full the volume is, and how much
// pressure that means. Every decision behind those two channels is a pure function here —
// the tier, the fill mapping and the strings — so they are unit-testable without a status
// item, and `AppDelegate` only pushes values at the button.
//
// The default style, `Compact`, is not drawn at all: it is one line of the menu bar's own
// text — the free-space figure in whole gigabytes with its unit attached, `41 GB` — at the
// size the bar uses for everything else, in the bar's own label colour. It spends no glyph and
// no smaller type on the message, because the legible thing in a real menu bar is a
// normal-sized line of text; the only hue it ever takes is vermilion, and only at the alert
// tier. The next style down, `Stack`, is the two-line version of the same figure: the number
// drawn big and the unit it belongs to — `GB free` — drawn small underneath, both lines using
// the bar's whole height, and with the alert on the small line and nowhere else. The `Bar`
// style is the classic RAM monitor: a slim 18 × 6 pt track filled
// from the left with the used share, next to the free-space figure in whole gigabytes
// (` 41 GB`). The cylinder that replaced the ring — a 16 pt hard-drive silhouette that fills
// from the bottom like a fuel tank — is still there as the `Disk` style. Where a glyph carries
// no digits, the exact figures live in the two places it cannot reach: the tooltip and the first
// line of the dropdown, which every style shares.

/// Pressure tier of the gauge — a pure function of free bytes, total bytes and the alert
/// threshold (see `MenuBarGauge.tier`).
enum GaugeTier: Sendable, Equatable {
    /// Room to spare.
    case calm
    /// Filling up.
    case busy
    /// Running out.
    case alert

    /// The fill colour — and the outline colour of the cylinder — at the two pressure tiers. The
    /// `Compact` style ignores it for amber: a whole line of tinted text is what that style
    /// exists to avoid, so it takes only the alert hue — and the `Stack` style ignores it for
    /// amber for the same reason (see `stackCaptionColor`).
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

    // MARK: Stack geometry
    //
    // The `Stack` style is two lines inside one image: the free-space figure in whole
    // gigabytes drawn big, and the unit it belongs to drawn small underneath. The box is the
    // status bar's whole thickness — 22 pt — and each line is pinned to one edge of it with a
    // point of air, so the pair spends every point of room the bar gives a title instead of
    // floating in the middle of it; nothing is left for the system to scale down. It is as wide
    // as the wider of the two lines needs, which at these sizes is always the caption. Both
    // lines are placed by baseline and centred on each other, so the figure never shifts its
    // baseline when the digit count changes: `5`, `41` and `512` sit on the same line, and the
    // item keeps one steady width between polls.

    /// The status bar's thickness, in points — the room the box has, and the ceiling the system
    /// would scale anything taller down from.
    static let stackBarThickness: CGFloat = 22
    /// Height of the stack box, in points: the whole bar. The 20 pt box left a point of the
    /// bar's height unused on the top and the bottom alike, and the only place that point could
    /// go was the type — which is what the caption needed.
    static let stackHeight: CGFloat = stackBarThickness
    /// Point size of the big line: the free-space figure.
    static let stackBigSize: CGFloat = 13
    /// Point size of the small line: the unit the figure is counted in. Seven points was a
    /// shape to be guessed at, not a word to be read; nine is the size a caption has to be to
    /// say `GB free` out loud at a glance.
    static let stackSmallSize: CGFloat = 9
    /// Letterspacing on the small line, in points. Halved from the 7 pt design: at 9 pt the
    /// glyphs already stand apart on their own, and every point of tracking is a point of width
    /// the item has to pay for.
    static let stackTracking: CGFloat = 0.4
    /// Air held between the ink and the edge of the box — a point above the figure's cap and a
    /// point below the caption's baseline, so the pair fills the bar without any of it running
    /// into an edge.
    static let stackInset: CGFloat = 1
    /// Air between the two lines of ink: the big baseline down to the top of the small caps.
    /// Derived rather than designed: the box is the bar's whole thickness and both lines are
    /// pinned to an edge of it, so what is left between them is the gap — and it is wide enough
    /// that the two never run together.
    static var stackGap: CGFloat {
        stackHeight - stackInset * 2 - stackBigFont.capHeight - stackSmallFont.capHeight
    }
    /// Air held at each side of the box, so neither line is flush with its edge.
    static let stackAir: CGFloat = 1

    /// The face of the big line: mono bold, so the digits keep their column between polls.
    static var stackBigFont: NSFont {
        NSFont.monospacedSystemFont(ofSize: stackBigSize, weight: .bold)
    }

    /// The face of the small line: the same mono, half the size.
    static var stackSmallFont: NSFont {
        NSFont.monospacedSystemFont(ofSize: stackSmallSize, weight: .regular)
    }

    /// The height of the ink: the big line's cap height, the gap, the small line's cap height.
    /// Both lines are counted up from their baseline — digits and caps have no descenders — so
    /// this is the whole vertical story of the glyph, and it is the box less the two insets.
    static var stackBlockHeight: CGFloat {
        stackBigFont.capHeight + stackGap + stackSmallFont.capHeight
    }

    /// The baseline of the big line, in the box's own bottom-up coordinates: the ceiling of the
    /// box, an inset down, the figure's cap height above that — so the number is top-aligned to
    /// the bar rather than centred in whatever is left over.
    static func stackBigBaseline(in bounds: NSRect) -> CGFloat {
        bounds.maxY - stackInset - stackBigFont.capHeight
    }

    /// The baseline of the small line — its ink sits above it and stops there, an inset off the
    /// floor of the box, so the caption is bottom-aligned the way the figure is top-aligned and
    /// the gap between them is the room the box has left.
    static func stackSmallBaseline(in bounds: NSRect) -> CGFloat {
        bounds.minY + stackInset
    }

    /// The advance Core Text gives one line of the stack — the same measurement the drawing
    /// centres on, so the box and the ink can never disagree about where the middle is. The ink
    /// is a placeholder: colour takes no part in an advance.
    static func stackAdvance(_ text: String, font: NSFont, tracking: CGFloat = 0) -> CGFloat {
        let line = stackLine(text, font: font, color: .black, tracking: tracking)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// Width of the whole stack for one figure, in points: the wider of the two lines plus the
    /// air on each side, rounded up to a whole point so the box and its pixels line up. The
    /// caption is the wider line at every figure the app can show, so the width does not move
    /// as the number of digits does.
    static func stackWidth(free: Int64) -> CGFloat {
        ceil(max(
            stackAdvance(stackFigure(free: free), font: stackBigFont),
            stackAdvance(stackCaption, font: stackSmallFont, tracking: stackTracking)
        ) + stackAir * 2)
    }

    // MARK: Compact geometry
    //
    // The `Compact` style is not drawn at all: it is the status item's own title — one line of
    // the menu font at the size the menu bar uses for everything else — so the system places it
    // on the bar's baseline like any other menu-bar text. The only geometry here is the width
    // the title measures, which is the whole claim the style makes on the bar's room.

    /// The face of the compact title: the menu bar's own monospaced face at the menu bar's own
    /// size. There is deliberately no second size — the illegible thing about the stack was the
    /// 7 pt line, and a style that is one line has nothing small left to shrink.
    static var compactFont: NSFont { menuFont }

    /// Width of the compact title in points, for one figure: the advance of the text itself, in
    /// the menu font. The status item adds its own padding on top of this.
    static func compactWidth(free: Int64) -> CGFloat {
        NSAttributedString(string: compactFigure(free: free), attributes: [
            .font: compactFont,
        ]).size().width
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

    /// The stack's big line: the menu bar's own label colour at every tier, with no tier
    /// argument to ignore either. The figure is the one thing in the title the eye is looking
    /// for, so it keeps the ink that is guaranteed to read on a light bar, a dark bar and a
    /// saturated wallpaper alike; the caption underneath is where the pressure goes.
    static var stackNumberColor: NSColor { NSColor.labelColor }

    /// The stack's small line whenever there is nothing to signal: the menu bar's secondary ink —
    /// the rank a caption occupies in any two-line label, and dynamic for a light or a dark bar.
    static var stackCaptionInk: NSColor { NSColor.secondaryLabelColor }

    /// The stack's small line at the alert tier: the brighter vermilion — the dark appearance's
    /// lift of the theme's accent (#D9663F) — used in *both* appearances on purpose. The caption
    /// is a 9 pt line under a full-size figure, and the darker #B3401F goes muddy on a saturated
    /// wallpaper; the lifted hue is the one that keeps the style's only signal readable on a
    /// light bar, a dark bar and a blue one alike.
    static let stackCaptionAlert = NSColor(ledgerHex: 0xD9663F)

    /// The stack's small line: the neutral secondary ink at the ink and amber tiers, vermilion
    /// only at alert.
    ///
    /// The tint lives on the caption and not on the figure on purpose: the number is the thing
    /// you are reading, and a hue across both lines is the all-orange title the bar already
    /// learned to avoid. Amber is left out for the same reason the `Compact` style leaves it
    /// out — a small ochre line on a coloured bar is neither legible nor urgent, and the middle
    /// tier is a warning rather than an emergency. So the caption says one of two things: the
    /// unit it names, in neutral ink, or vermilion.
    static func stackCaptionColor(for tier: GaugeTier) -> NSColor {
        switch tier {
        case .calm, .busy: stackCaptionInk
        case .alert: stackCaptionAlert
        }
    }

    /// The compact title's ink: the menu bar's own label colour at the ink and amber tiers,
    /// vermilion only at alert.
    ///
    /// Amber is left out on purpose. The middle tier is a warning rather than an emergency, and a
    /// hue across a whole line of text is exactly the orange-on-blue title that stopped being
    /// readable on a colourful wallpaper: label colour is the one ink guaranteed to read on a
    /// light bar, a dark bar and a saturated one alike. Vermilion is kept, because at the alert
    /// tier the text is the only channel the style has — the pressure has to be said somehow,
    /// and it is said once, across the whole title, never on part of it.
    static func compactColor(for tier: GaugeTier) -> NSColor {
        switch tier {
        case .calm, .busy: NSColor.labelColor
        case .alert: Ledger.accentNS
        }
    }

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

    /// `41` — the big line of the `Stack` style: the free-space figure in whole gigabytes,
    /// digits alone, because the unit is the line underneath. Floored, never rounded up, so
    /// the menu bar cannot overstate the room left; a nearly-full disk reads `0`, which is the
    /// truth at this resolution. The exact figure stays in the tooltip and the dropdown.
    static func stackFigure(free: Int64) -> String {
        ByteFormat.wholeGigabytes(free)
    }

    /// `GB free` — the small line of the `Stack` style: the unit and the direction, the same
    /// words whatever the figure above it says.
    static let stackCaption = "GB free"

    /// `41 GB` — the whole `Compact` title: the same integer figure the `Bar` style prints beside
    /// its glyph, with the unit attached, because there is no second line to carry it. Reuse is
    /// the point: one formatting rule for every whole-gigabyte readout in the app, floored and
    /// never rounded up, so the two styles can never disagree about what 41.9 GB free is called.
    /// The exact figure stays in the tooltip and the dropdown.
    static func compactFigure(free: Int64) -> String {
        barFigure(free: free)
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
    /// `Compact`, `Bar` and `Stack` also carry the free-space figure, so for those styles the
    /// figure is part of the signature: a poll that changes what the title says is a meaningful
    /// change. It is the figure the title actually prints — whole gigabytes — so a poll that
    /// moves the needle inside one gigabyte leaves the item alone.
    static func signature(style: MenuBarStyle, tier: GaugeTier, percent: Int, freeText: String = "") -> String {
        var parts = [style.rawValue, tier.label, String(percent)]
        if style == .compact || style == .bar || style == .stack { parts.append(freeText) }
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

    /// The `Compact` title: the integer figure and its unit as one line of the menu font, in the
    /// ink the tier rule allows — the bar's own label colour until the alert tier puts vermilion
    /// across the whole thing. The status item draws it as text, not as an image, so the system
    /// does the vertical centring and the font is exactly the bar's own.
    static func compactTitle(free: Int64, tier: GaugeTier) -> NSAttributedString {
        NSAttributedString(string: compactFigure(free: free), attributes: [
            .font: compactFont,
            .foregroundColor: compactColor(for: tier),
        ])
    }

    /// The `Stack` title: both lines in one image, so the status item draws the pair as a
    /// unit and the two lines can never drift apart. Not a template image — the caption's tier
    /// tint is half the message, and a template would flatten it to the label colour.
    ///
    /// The handler runs each time the item draws, inside the button's appearance, which is
    /// what lets the label and secondary inks follow a light or dark menu bar.
    static func stackImage(free: Int64, tier: GaugeTier) -> NSImage {
        let image = NSImage(
            size: NSSize(width: stackWidth(free: free), height: stackHeight),
            flipped: false
        ) { bounds in
            drawStack(in: bounds, free: free, tier: tier)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "\(stackFigure(free: free)) gigabytes free (\(tier.label))"
        return image
    }

    /// How wide the whole `Stack` title is, in points — the image is the whole title, since
    /// the style draws no text beside it. The status item adds its own padding on top.
    static func stackTitleWidth(free: Int64) -> CGFloat {
        stackWidth(free: free)
    }

    /// One line of the stack, as Core Text draws it: the face, the ink, the letterspacing.
    static func stackLine(_ text: String, font: NSFont, color: NSColor, tracking: CGFloat = 0) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if tracking > 0 { attributes[.kern] = tracking }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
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

    /// The stack: the figure over its unit, both centred on the box's middle and both placed by
    /// baseline. The figure goes first and the caption second, but neither can overlap the
    /// other — the gap between them is part of the box's height, not an afterthought.
    private static func drawStack(in bounds: NSRect, free: Int64, tier: GaugeTier) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawStackLine(
            stackLine(stackFigure(free: free), font: stackBigFont, color: stackNumberColor),
            in: bounds, baseline: stackBigBaseline(in: bounds), ctx: ctx
        )
        drawStackLine(
            stackLine(stackCaption, font: stackSmallFont, color: stackCaptionColor(for: tier), tracking: stackTracking),
            in: bounds, baseline: stackSmallBaseline(in: bounds), ctx: ctx
        )
    }

    /// Draws one line centred in the box, on the baseline it is given. `CTLineDraw` puts the
    /// baseline exactly where it is told and the advance it reports is the one `stackWidth`
    /// sized the box with, so the figure keeps its column and its centre as the digits change.
    private static func drawStackLine(_ line: CTLine, in bounds: NSRect, baseline: CGFloat, ctx: CGContext) {
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        ctx.textPosition = NSPoint(x: bounds.midX - advance / 2, y: baseline)
        CTLineDraw(line, ctx)
    }
}
