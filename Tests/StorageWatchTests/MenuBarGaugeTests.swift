import AppKit
import Foundation
import Testing
@testable import StorageWatch

/// The menu-bar disk gauge: the pressure tier, the fill mapping, the strings that carry the
/// exact numbers, the drawn stack, bar and cylinder, and the settings key that picks the style.
///
/// Everything here is a pure function or an offscreen draw — no status item, no window.
struct MenuBarGaugeTests {
    private let gb: Int64 = 1_000_000_000

    // MARK: - Tier boundaries

    @Test("ink below 75% used, amber from 75%, vermilion from 90%")
    func tierBoundaries() {
        // The alert threshold is switched off in these cases: the percentage alone decides.
        let none: Int64 = 0

        // 74.9 % used — still ink.
        #expect(MenuBarGauge.tier(free: 25_100_000_000, total: 100 * gb, thresholdBytes: none) == .calm)
        // 75 % used — amber, inclusive.
        #expect(MenuBarGauge.tier(free: 25 * gb, total: 100 * gb, thresholdBytes: none) == .busy)
        // 89.9 % used — still amber.
        #expect(MenuBarGauge.tier(free: 10_100_000_000, total: 100 * gb, thresholdBytes: none) == .busy)
        // 90 % used — vermilion, inclusive, however much free space is left.
        #expect(MenuBarGauge.tier(free: 10 * gb, total: 100 * gb, thresholdBytes: none) == .alert)
        #expect(MenuBarGauge.tier(free: 9_900_000_000, total: 100 * gb, thresholdBytes: none) == .alert)

        // Empty and full.
        #expect(MenuBarGauge.tier(free: 100 * gb, total: 100 * gb, thresholdBytes: none) == .calm)
        #expect(MenuBarGauge.tier(free: 0, total: 100 * gb, thresholdBytes: none) == .alert)
        // An unknown volume is never alarming.
        #expect(MenuBarGauge.tier(free: 0, total: 0, thresholdBytes: none) == .calm)
    }

    @Test("the alert threshold flips the tier one byte either side")
    func thresholdBoundary() {
        let threshold: Int64 = 20 * gb
        // Heavily used but free space still above the threshold: amber, not red.
        #expect(MenuBarGauge.tier(free: 25 * gb, total: 100 * gb, thresholdBytes: threshold) == .busy)
        // Sitting exactly on the threshold is still the amber tier...
        #expect(MenuBarGauge.tier(free: 20 * gb, total: 100 * gb, thresholdBytes: threshold) == .busy)
        // ...one byte under it is vermilion.
        #expect(MenuBarGauge.tier(free: 20 * gb - 1, total: 100 * gb, thresholdBytes: threshold) == .alert)
        // The threshold wins even when the used share is small.
        #expect(MenuBarGauge.tier(free: 5 * gb, total: 4_000 * gb, thresholdBytes: threshold) == .alert)
        // A threshold of 0 (or a negative one) never fires on its own.
        #expect(MenuBarGauge.tier(free: 60 * gb, total: 100 * gb, thresholdBytes: 0) == .calm)
        #expect(MenuBarGauge.tier(free: 60 * gb, total: 100 * gb, thresholdBytes: -1) == .calm)
        #expect(MenuBarGauge.belowThreshold(free: 20 * gb, thresholdBytes: 20 * gb) == false)
        #expect(MenuBarGauge.belowThreshold(free: 20 * gb - 1, thresholdBytes: 20 * gb) == true)
    }

    @Test("the worse of the two conditions decides the tier")
    func worstConditionWins() {
        let threshold: Int64 = 20 * gb
        // Under the threshold and past 90 %: one answer — alert.
        #expect(MenuBarGauge.tier(free: 5 * gb, total: 100 * gb, thresholdBytes: threshold) == .alert)
        // Past 90 % with no threshold at all: alert.
        #expect(MenuBarGauge.tier(free: 9 * gb, total: 100 * gb, thresholdBytes: 0) == .alert)
        // Neither: calm.
        #expect(MenuBarGauge.tier(free: 60 * gb, total: 100 * gb, thresholdBytes: threshold) == .calm)
    }

    // MARK: - Numbers

    @Test("used fraction and percent clamp, round and survive a broken total")
    func numbers() {
        #expect(MenuBarGauge.usedFraction(free: 25 * gb, total: 100 * gb) == 0.75)
        #expect(MenuBarGauge.usedFraction(free: 0, total: 100 * gb) == 1)
        // Free space above the total (a volume that shrank under us) clamps, never goes negative.
        #expect(MenuBarGauge.usedFraction(free: 200 * gb, total: 100 * gb) == 0)
        #expect(MenuBarGauge.usedFraction(free: -5, total: 100 * gb) == 1)
        #expect(MenuBarGauge.usedFraction(free: 10 * gb, total: 0) == 0)

        #expect(MenuBarGauge.usedPercent(free: 25 * gb, total: 100 * gb) == 75)
        // 91.5 % rounds up to 92, 91.4 % rounds down to 91.
        #expect(MenuBarGauge.usedPercent(free: 8_500_000_000, total: 100 * gb) == 92)
        #expect(MenuBarGauge.usedPercent(free: 8_600_000_000, total: 100 * gb) == 91)
        #expect(MenuBarGauge.percentTitle(free: 8_600_000_000, total: 100 * gb) == "91%")
    }

    @Test("the degree mapping runs 0% to nothing and 100% to a full circle, monotonically")
    func arcMapping() {
        #expect(MenuBarGauge.arcDegrees(usedFraction: 0) == 0)
        #expect(MenuBarGauge.arcDegrees(usedFraction: 1) == MenuBarGauge.fullSweep)
        #expect(MenuBarGauge.arcDegrees(usedFraction: 0.5) == 180)
        #expect(MenuBarGauge.arcDegrees(usedFraction: 0.25) == 90)
        // Clamped at both ends, and nothing unrepresentable leaks through.
        #expect(MenuBarGauge.arcDegrees(usedFraction: -3) == 0)
        #expect(MenuBarGauge.arcDegrees(usedFraction: 7) == MenuBarGauge.fullSweep)
        #expect(MenuBarGauge.arcDegrees(usedFraction: .nan) == 0)

        // Monotonic: every step up in usage is a step up in sweep, never a step back.
        let steps = stride(from: 0.0, through: 1.0, by: 0.01).map { MenuBarGauge.arcDegrees(usedFraction: $0) }
        #expect(steps.count == 101)
        for index in 1..<steps.count {
            #expect(steps[index] > steps[index - 1], "sweep must grow with usage at \(index)%")
        }
    }

    @Test("the cylinder maps 0% to an empty outline and 100% to a full tank, monotonically")
    func fillMapping() {
        #expect(MenuBarGauge.fillFraction(usedFraction: 0) == 0)
        #expect(MenuBarGauge.fillFraction(usedFraction: 1) == 1)
        #expect(MenuBarGauge.fillFraction(usedFraction: 0.5) == 0.5)
        #expect(MenuBarGauge.fillFraction(usedFraction: 0.25) == 0.25)
        // Clamped at both ends, and nothing unrepresentable leaks through.
        #expect(MenuBarGauge.fillFraction(usedFraction: -3) == 0)
        #expect(MenuBarGauge.fillFraction(usedFraction: 7) == 1)
        #expect(MenuBarGauge.fillFraction(usedFraction: .nan) == 0)
        // An unrepresentable reading is treated as nothing to show, never as a full tank.
        #expect(MenuBarGauge.fillFraction(usedFraction: .infinity) == 0)

        // Monotonic, and the same mapping the ring used in its own unit.
        for step in 0...100 {
            let fraction = Double(step) / 100
            #expect(MenuBarGauge.fillFraction(usedFraction: fraction) * MenuBarGauge.fullSweep
                == MenuBarGauge.arcDegrees(usedFraction: fraction))
            if step > 0 {
                #expect(MenuBarGauge.fillFraction(usedFraction: fraction)
                    > MenuBarGauge.fillFraction(usedFraction: fraction - 0.01))
            }
        }
    }

    // MARK: - Colours

    /// The sRGB form of a dynamic colour as a given appearance sees it.
    private func srgb(_ color: NSColor, in appearanceName: NSAppearance.Name) -> NSColor? {
        guard let appearance = NSAppearance(named: appearanceName) else { return nil }
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        return resolved
    }

    @Test("each tier has its own colour, and every colour follows the appearance")
    func tierColours() {
        let calm = GaugeTier.calm.arcColor
        let busy = GaugeTier.busy.arcColor
        let alert = GaugeTier.alert.arcColor
        // Three tiers, three hues — amber is the menu-bar-only second hue.
        #expect(calm.usingColorSpace(.sRGB) != busy.usingColorSpace(.sRGB))
        #expect(busy.usingColorSpace(.sRGB) != alert.usingColorSpace(.sRGB))
        #expect(calm.usingColorSpace(.sRGB) != alert.usingColorSpace(.sRGB))

        // Vermilion is the theme accent, unchanged: #B3401F in the light, #D9663F in the dark.
        func hexes(_ color: NSColor?) -> [Int] {
            guard let color else { return [] }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return [Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())]
        }
        #expect(hexes(srgb(GaugeTier.alert.arcColor, in: .aqua)) == [0xB3, 0x40, 0x1F])
        #expect(hexes(srgb(GaugeTier.alert.arcColor, in: .darkAqua)) == [0xD9, 0x66, 0x3F])
        // Amber is lifted for the dark bar too, and is neither ink nor vermilion.
        #expect(hexes(srgb(GaugeTier.busy.arcColor, in: .aqua)) == [0x99, 0x60, 0x00])
        #expect(hexes(srgb(GaugeTier.busy.arcColor, in: .darkAqua)) == [0xE0, 0xA2, 0x4A])

        // Every token resolves differently per appearance, so the glyph follows the bar.
        #expect(srgb(calm, in: .aqua) != srgb(calm, in: .darkAqua))
        #expect(srgb(busy, in: .aqua) != srgb(busy, in: .darkAqua))
        #expect(srgb(MenuBarGauge.trackNS, in: .aqua) != srgb(MenuBarGauge.trackNS, in: .darkAqua))
        // The track is translucent ink: quieter than the calm arc, never invisible.
        #expect(MenuBarGauge.trackNS.alphaComponent < 1)
    }

    @Test("the outline is secondary ink at rest and the tier's own hue under pressure")
    func outlineColours() {
        // Calm: the silhouette is the quiet track, so an almost-empty disk is not a shout.
        #expect(srgb(MenuBarGauge.outlineColor(for: .calm), in: .aqua)
            == srgb(MenuBarGauge.trackNS, in: .aqua))
        // Amber and vermilion take the whole glyph, not just the fill.
        #expect(srgb(MenuBarGauge.outlineColor(for: .busy), in: .aqua)
            == srgb(GaugeTier.busy.arcColor, in: .aqua))
        #expect(srgb(MenuBarGauge.outlineColor(for: .alert), in: .darkAqua)
            == srgb(GaugeTier.alert.arcColor, in: .darkAqua))
        // The calm outline still follows the appearance — legible on a light and a dark bar.
        #expect(srgb(MenuBarGauge.outlineColor(for: .calm), in: .aqua)
            != srgb(MenuBarGauge.outlineColor(for: .calm), in: .darkAqua))
        #expect(srgb(MenuBarGauge.outlineColor(for: .busy), in: .aqua)
            != srgb(MenuBarGauge.outlineColor(for: .busy), in: .darkAqua))
        // And it is never the fill's own colour at rest: outline and fill have to disagree.
        #expect(srgb(MenuBarGauge.outlineColor(for: .calm), in: .aqua)
            != srgb(GaugeTier.calm.arcColor, in: .aqua))
    }

    // MARK: - Strings

    @Test("the tooltip and the dropdown line keep the exact numbers")
    func strings() {
        let free: Int64 = 39_500_000_000
        let total: Int64 = 494_000_000_000
        // 454.5 / 494 = 92 % used.
        #expect(MenuBarGauge.usedPercent(free: free, total: total) == 92)
        #expect(
            MenuBarGauge.tooltip(free: free, total: total)
                == "39.5 GB free · 92% used · click for StorageWatch"
        )
        #expect(
            MenuBarGauge.menuLine(free: free, total: total)
                == "39.5 GB free of 494.0 GB · 92% used"
        )
        #expect(MenuBarGauge.numbers(free: free, total: total) == "39.5 GB free · 92% used")
        // The dropdown line carries free, total and used % — everything the wide title said,
        // plus the total.
        let line = MenuBarGauge.menuLine(free: free, total: total)
        #expect(line.contains("39.5 GB"))
        #expect(line.contains("494.0 GB"))
        #expect(line.contains("92%"))
    }

    // MARK: - Redraw gate

    @Test("the redraw signature moves only with the style, the tier or the rounded percent")
    func signatureGate() {
        let base = MenuBarGauge.signature(style: .disk, tier: .calm, percent: 91)
        // A fifth of a point of usage does not change what the glyph looks like.
        #expect(base == MenuBarGauge.signature(style: .disk, tier: .calm, percent: 91))
        #expect(base != MenuBarGauge.signature(style: .disk, tier: .calm, percent: 92))
        #expect(base != MenuBarGauge.signature(style: .disk, tier: .busy, percent: 91))
        #expect(base != MenuBarGauge.signature(style: .percent, tier: .calm, percent: 91))
        #expect(base != MenuBarGauge.signature(style: .text, tier: .calm, percent: 91))
    }

    // MARK: - The glyph

    /// Paints the glyph offscreen inside `appearanceName` at `scale` pixels per point and
    /// hands back the bitmap, so a test can count pixels, probe a column or write a PNG.
    @MainActor
    private func render(fraction: Double, tier: GaugeTier, in appearanceName: NSAppearance.Name, scale: Int) throws -> NSBitmapImageRep {
        let side = Int(MenuBarGauge.side)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side * scale, pixelsHigh: side * scale,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        // `scale` px for a 16 pt image: the menu bar asks for 2x, the sheet is drawn at 4x.
        rep.size = NSSize(width: side, height: side)
        let appearance = try #require(NSAppearance(named: appearanceName))
        let glyph = MenuBarGauge.image(fraction: fraction, tier: tier)
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            glyph.draw(in: NSRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// True when a pixel is the tier's own colour at full opacity — so a draw that silently
    /// flattened to the label colour would fail here, not on a menu bar.
    private func isTierInk(_ pixel: NSColor, _ want: NSColor) -> Bool {
        guard pixel.alphaComponent > 0.9, let srgb = pixel.usingColorSpace(.sRGB) else { return false }
        var r = CGFloat(0), g = CGFloat(0), b = CGFloat(0), a = CGFloat(0)
        var wr = CGFloat(0), wg = CGFloat(0), wb = CGFloat(0), wa = CGFloat(0)
        srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        want.getRed(&wr, green: &wg, blue: &wb, alpha: &wa)
        let tolerance: CGFloat = 8 / 255
        return abs(r - wr) <= tolerance && abs(g - wg) <= tolerance && abs(b - wb) <= tolerance
    }

    /// Pixels the glyph covers, and pixels that carry the tier's own colour.
    @MainActor
    private func inspect(fraction: Double, tier: GaugeTier, in appearanceName: NSAppearance.Name) throws -> (painted: Int, arc: Int) {
        // 32 px for a 16 pt image: the @2x the menu bar asks for.
        let rep = try render(fraction: fraction, tier: tier, in: appearanceName, scale: 2)
        let want = try #require(srgb(tier.arcColor, in: appearanceName))
        var painted = 0
        var arc = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let pixel = rep.colorAt(x: x, y: y) else { continue }
                if pixel.alphaComponent > 0 { painted += 1 }
                if isTierInk(pixel, want) { arc += 1 }
            }
        }
        return (painted, arc)
    }

    /// Where the fill ends, in points above the glyph's floor: the tier's own colour walked
    /// straight up the middle of the glyph from just above the tank's floor, stopping where
    /// the ink stops. The slot's clearance band is jumped, not counted — the fill is not
    /// allowed to cover it, so a gap there is the design, not an empty tank. Nil when
    /// nothing is filled. This is what "half-full" has to read as, so it is what the test
    /// measures.
    @MainActor
    private func fillTop(fraction: Double, tier: GaugeTier, in appearanceName: NSAppearance.Name, scale: Int) throws -> Double? {
        let rep = try render(fraction: fraction, tier: tier, in: appearanceName, scale: scale)
        let want = try #require(srgb(tier.arcColor, in: appearanceName))
        let bounds = NSRect(x: 0, y: 0, width: MenuBarGauge.side, height: MenuBarGauge.side)
        let tank = MenuBarGauge.pathRect(in: bounds)
        let slot = MenuBarGauge.slotY(in: bounds)
        let bandLow = slot - MenuBarGauge.slotBand / 2
        let bandHigh = slot + MenuBarGauge.slotBand / 2
        let x = rep.pixelsWide / 2
        func inked(_ row: Int) -> Bool {
            // The glyph is drawn bottom-up, but a bitmap rep counts rows from the top.
            let y = rep.pixelsHigh - 1 - row
            guard y >= 0, y < rep.pixelsHigh, let pixel = rep.colorAt(x: x, y: y) else { return false }
            return isTierInk(pixel, want)
        }
        // One whole row above the floor, so antialiasing on the boundary cannot hide the
        // fill; capped at the outer edge of the top hairline, which is as high as ink goes.
        let floor = Int(((tank.minY + MenuBarGauge.outlineWidth / 2) * CGFloat(scale)).rounded())
        let ceiling = Int(((tank.maxY + MenuBarGauge.outlineWidth / 2) * CGFloat(scale)).rounded())
        var top: Double?
        var row = floor
        while row <= ceiling {
            let centre = (Double(row) + 0.5) / Double(scale)
            // Any row the clearance band touches, not just the ones it owns outright: the
            // band's edge antialiases into its neighbours, and a half-punched row is not ink.
            if Double(row + 1) / Double(scale) > bandLow, Double(row) / Double(scale) < bandHigh {
                // Look past the slot: if the tank continues above it, jump the clearance;
                // if not, the fill ends behind the slot and that is the honest answer.
                let above = Int((bandHigh * CGFloat(scale)).rounded(.up)) + 1
                guard inked(above) else { break }
                row = above
                continue
            }
            guard inked(row) else { break }
            top = centre
            row += 1
        }
        return top
    }

    /// True when the platter slot reads as a slot at this fill level: the line is inked and
    /// every whole row of the clearance around it is not — the tank stops short of it
    /// instead of drowning it. This is what keeps a full drive looking like a drive.
    @MainActor
    private func slotReads(fraction: Double, tier: GaugeTier, in appearanceName: NSAppearance.Name, scale: Int) throws -> Bool {
        let rep = try render(fraction: fraction, tier: tier, in: appearanceName, scale: scale)
        let bounds = NSRect(x: 0, y: 0, width: MenuBarGauge.side, height: MenuBarGauge.side)
        let slot = MenuBarGauge.slotY(in: bounds)
        let x = rep.pixelsWide / 2
        func alpha(_ row: Int) -> CGFloat {
            let y = rep.pixelsHigh - 1 - row
            guard y >= 0, y < rep.pixelsHigh, let pixel = rep.colorAt(x: x, y: y) else { return 0 }
            return pixel.alphaComponent
        }
        // The line itself carries ink…
        guard alpha(Int((slot * CGFloat(scale)).rounded())) > 0.3 else { return false }
        // …and the clearance on either side of it carries none.
        func clear(from y0: CGFloat, to y1: CGFloat) -> Bool {
            let low = Int((y0 * CGFloat(scale)).rounded(.up))
            let high = Int((y1 * CGFloat(scale)).rounded(.down)) - 1
            guard low <= high else { return true }
            for row in low...high where alpha(row) >= 0.1 { return false }
            return true
        }
        let half = MenuBarGauge.slotWidth / 2
        let band = MenuBarGauge.slotBand / 2
        return clear(from: slot + half, to: slot + band)
            && clear(from: slot - band, to: slot - half)
    }

    /// Inked pixels on the outermost row and column of the render — anything above zero
    /// means the glyph is clipped by its own box.
    @MainActor
    private func borderInk(fraction: Double, tier: GaugeTier, in appearanceName: NSAppearance.Name, scale: Int) throws -> Int {
        let rep = try render(fraction: fraction, tier: tier, in: appearanceName, scale: scale)
        var inked = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard x == 0 || y == 0 || x == rep.pixelsWide - 1 || y == rep.pixelsHigh - 1 else { continue }
                if let pixel = rep.colorAt(x: x, y: y), pixel.alphaComponent > 0 { inked += 1 }
            }
        }
        return inked
    }

    @Test("the cylinder is a 16pt non-template glyph that paints its tier colour in both appearances", arguments: [
        GaugeTier.calm, .busy, .alert,
    ])
    @MainActor
    func glyph(tier: GaugeTier) throws {
        let image = MenuBarGauge.image(
            fraction: MenuBarGauge.usedFraction(free: 25 * gb, total: 100 * gb),
            tier: tier
        )
        #expect(image.size == NSSize(width: 16, height: 16))
        // A template image is flattened to the label colour, which would drop the tier.
        #expect(!image.isTemplate)
        #expect(image.accessibilityDescription?.contains("75% used") == true)
        #expect(image.accessibilityDescription?.contains(tier.label) == true)

        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let seen = try inspect(fraction: 0.75, tier: tier, in: name)
            #expect(seen.painted > 200, "\(tier) must cover pixels of the bar in \(name.rawValue)")
            // Three quarters of the tank: hundreds of pixels, all in the tier's own colour.
            #expect(seen.arc > 60, "\(tier) must paint \(tier.arcColor) in \(name.rawValue)")
        }
    }

    @Test("an empty disk draws the outline only, a full one fills to the top")
    @MainActor
    func glyphFill() throws {
        let empty = try inspect(fraction: 0, tier: .calm, in: .aqua)
        let full = try inspect(fraction: 1, tier: .alert, in: .aqua)
        // The hairline silhouette is always there; at 0 % nothing is filled inside it.
        #expect(empty.painted > 100)
        #expect(empty.arc == 0)
        #expect(full.painted > empty.painted)
        #expect(full.arc > empty.arc)
        #expect(MenuBarGauge.image(fraction: .nan, tier: .calm).size.width == 16)
    }

    @Test("the percent title is monospaced text in the tier colour")
    @MainActor
    func attributedTitle() {
        let title = MenuBarGauge.attributedTitle("91%", color: GaugeTier.alert.arcColor)
        #expect(title.string == "91%")
        // The same monospaced face the text style uses, tinted with the tier.
        #expect(title.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == MenuBarGauge.menuFont)
        #expect(title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != nil)
    }

    // MARK: - Settings

    @Test("the menu-bar style round-trips through the persisted settings")
    @MainActor
    func styleRoundTrip() throws {
        for style in MenuBarStyle.allCases {
            var settings = AppSettings.default
            settings.menuBarStyle = style
            let data = try JSONEncoder.settingsEncoding.encode(settings)
            let decoded = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: data)
            #expect(decoded == settings)
            #expect(decoded.menuBarStyle == style)
            // The key is there, with the short stable raw value.
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["menuBarStyle"] as? String == style.rawValue)
        }
    }

    @Test("the style survives a settings store reload from a scratch suite")
    @MainActor
    func styleThroughStore() throws {
        let suiteName = "pt.trinkes.storagewatch.test.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: suiteName) else { Issue.record("no suite"); return }
        defer { suite.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: suite)
        // A scratch suite has no stored preference, so the default style is the compact line.
        #expect(store.settings.menuBarStyle == .compact)
        store.update { settings in settings.menuBarStyle = .percent }
        #expect(SettingsStore(defaults: suite).settings.menuBarStyle == .percent)
        store.update { settings in settings.menuBarStyle = .text }
        let reloaded = SettingsStore(defaults: suite)
        #expect(reloaded.settings.menuBarStyle == .text)
        // Writing the new key does not disturb its neighbours.
        #expect(reloaded.settings.alertThresholdBytes == AppSettings.default.alertThresholdBytes)
    }

    @Test("the style key is short, stable and defaults to the compact line")
    func styleKey() throws {
        #expect(MenuBarStyle.default == .compact)
        #expect(MenuBarStyle.compact.rawValue == "compact")
        #expect(MenuBarStyle.stack.rawValue == "stack")
        #expect(MenuBarStyle.bar.rawValue == "bar")
        #expect(MenuBarStyle.disk.rawValue == "disk")
        #expect(MenuBarStyle.text.rawValue == "text")
        #expect(MenuBarStyle.percent.rawValue == "percent")
        #expect(MenuBarStyle.ordered == [.compact, .stack, .bar, .disk, .text, .percent])
        #expect(MenuBarStyle.allCases.count == 6)
        #expect(MenuBarStyle.compact.label == "Compact")
        #expect(MenuBarStyle.stack.label == "Stack")
        #expect(MenuBarStyle.bar.label == "Bar")
        #expect(MenuBarStyle.disk.label == "Disk")
        #expect(MenuBarStyle.text.label == "Text")
        #expect(MenuBarStyle.percent.label == "Percent")

        // A settings blob from before the gauge existed has no key at all: the compact line is
        // what such a user gets — nobody who chose a style is moved off it — and so does
        // everything else in the file.
        let older = """
        {"alertThresholdBytes":5000000000,"staleDays":3,"pollIntervalSeconds":90,\
        "preferTrashOverCommands":true,"includeGenericCacheBreakdown":false,\
        "genericCacheLimit":15,"sampleInterval":"6h","scanRoots":["~/projects"]}
        """
        let decoded = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: Data(older.utf8))
        #expect(decoded.menuBarStyle == .compact)
        #expect(decoded.alertThresholdBytes == 5_000_000_000)
        #expect(decoded.staleDays == 3)
        #expect(decoded.pollIntervalSeconds == 90)
        #expect(decoded.sampleInterval == .sixHours)
        // A value written by a future build decodes back to the default rather than
        // discarding the file.
        let unknown = #"{"menuBarStyle":"dial","alertThresholdBytes":7000000000}"#
        let forward = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: Data(unknown.utf8))
        #expect(forward.menuBarStyle == .compact)
        #expect(forward.alertThresholdBytes == 7_000_000_000)
    }

    @Test("a stored choice beats the compact default, whatever the default is")
    func storedChoiceWins() throws {
        // The five styles the app shipped before the compact line, read back from a real
        // settings file: each one keeps its own slot instead of being reset to the new default.
        for style in [MenuBarStyle.stack, .bar, .disk, .text, .percent] {
            let blob = #"{"menuBarStyle":"\#(style.rawValue)","alertThresholdBytes":7000000000}"#
            let decoded = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: Data(blob.utf8))
            #expect(decoded.menuBarStyle == style)
            #expect(decoded.alertThresholdBytes == 7_000_000_000)
        }
        // The default only ever applies where the key is missing entirely.
        let missing = #"{"alertThresholdBytes":7000000000}"#
        #expect(try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: Data(missing.utf8)).menuBarStyle == .compact)
        #expect(AppSettings.default.menuBarStyle == .compact)
        // And the compact line round-trips through the encoder as its own short key.
        var settings = AppSettings.default
        settings.menuBarStyle = .compact
        let object = try #require(try JSONSerialization.jsonObject(
            with: JSONEncoder.settingsEncoding.encode(settings)
        ) as? [String: Any])
        #expect(object["menuBarStyle"] as? String == "compact")
    }
    @Test("the name the ring builds wrote still selects the gauge")
    func legacyRingKey() throws {
        // Settings on a real machine say "ring". The cylinder took that slot, so the old
        // name decodes to it instead of silently falling back to whatever the default is.
        let stored = #"{"menuBarStyle":"ring","alertThresholdBytes":9000000000}"#
        let decoded = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: Data(stored.utf8))
        #expect(decoded.menuBarStyle == .disk)
        #expect(decoded.alertThresholdBytes == 9_000_000_000)
        // The new name round-trips, and the old one is never written again.
        var settings = AppSettings.default
        settings.menuBarStyle = .disk
        let data = try JSONEncoder.settingsEncoding.encode(settings)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["menuBarStyle"] as? String == "disk")
    }

    // MARK: - Cylinder geometry

    @Test("the drive is a wide, short silhouette whose outline, tank and slot fit the box")
    func cylinderGeometry() {
        let bounds = NSRect(x: 0, y: 0, width: MenuBarGauge.side, height: MenuBarGauge.side)
        let drive = MenuBarGauge.driveRect(in: bounds)
        let tank = MenuBarGauge.pathRect(in: bounds)

        // Wider than tall, ~15 × 11 pt, centred in the 16 pt box.
        #expect(drive.width == 15 && drive.height == 11)
        #expect(drive.width > drive.height)
        #expect(drive.midX == bounds.midX)
        #expect(drive.midY == bounds.midY)
        // The stroke is laid on a centreline inset from the silhouette, so the inked shape
        // is the silhouette itself and it never reaches the edge of the glyph.
        let inked = tank.insetBy(dx: -MenuBarGauge.outlineWidth / 2, dy: -MenuBarGauge.outlineWidth / 2)
        #expect(abs(inked.minX - drive.minX) < 0.001)
        #expect(abs(inked.maxX - drive.maxX) < 0.001)
        #expect(abs(inked.minY - drive.minY) < 0.001)
        #expect(abs(inked.maxY - drive.maxY) < 0.001)
        #expect(drive.minX > 0 && drive.maxX < bounds.maxX)
        #expect(drive.minY > 0 && drive.maxY < bounds.maxY)
        // The tank is the stroked path: one rect, one corner radius, shared by the outline
        // and by the fill's clip — which is what keeps the two from showing a double border.
        #expect(tank == MenuBarGauge.silhouette(in: bounds).bounds)
        #expect(MenuBarGauge.pathCorner > 0)
        #expect(tank.width > 0 && tank.height > 8)
        // The slot sits in the top third of the tank, and its whole clearance band fits
        // inside the visible interior, clear of the hairline on every side.
        let slot = MenuBarGauge.slotY(in: bounds)
        let visible = tank.insetBy(dx: MenuBarGauge.outlineWidth / 2, dy: MenuBarGauge.outlineWidth / 2)
        #expect(slot > visible.midY)
        #expect(slot - MenuBarGauge.slotBand / 2 > visible.minY)
        #expect(slot + MenuBarGauge.slotBand / 2 < visible.maxY)
        #expect(tank.minX + MenuBarGauge.slotInset > tank.minX)
        #expect(tank.maxX - MenuBarGauge.slotInset < tank.maxX)
        // The clearance is a real gap: the band is wider than the line drawn in it.
        #expect(MenuBarGauge.slotBand > MenuBarGauge.slotWidth)
        #expect(MenuBarGauge.minFillHeight < tank.height)
    }

    @Test("a non-zero share always shows ink, and zero shows none")
    func minimumFill() {
        let bounds = NSRect(x: 0, y: 0, width: MenuBarGauge.side, height: MenuBarGauge.side)
        let tank = MenuBarGauge.pathRect(in: bounds)
        // Empty is empty: nothing is drawn at all.
        #expect(MenuBarGauge.fillHeight(in: bounds, fraction: 0) == 0)
        #expect(MenuBarGauge.fillHeight(in: bounds, fraction: .nan) == 0)
        #expect(MenuBarGauge.fillHeight(in: bounds, fraction: -1) == 0)
        // A sliver of a percent still renders a 2 pt band of ink, not a vanishing hairline.
        #expect(MenuBarGauge.fillHeight(in: bounds, fraction: 0.001) == MenuBarGauge.minFillHeight)
        #expect(MenuBarGauge.fillHeight(in: bounds, fraction: 0.1) == MenuBarGauge.minFillHeight)
        // Past the floor, the height is the used share of the tank, and it never overflows.
        #expect(abs(MenuBarGauge.fillHeight(in: bounds, fraction: 0.5) - tank.height / 2) < 0.001)
        #expect(MenuBarGauge.fillHeight(in: bounds, fraction: 1) == tank.height)
        #expect(MenuBarGauge.fillHeight(in: bounds, fraction: 7) == tank.height)
        // Monotonic, floor included.
        for step in 1...100 {
            let fraction = Double(step) / 100
            #expect(MenuBarGauge.fillHeight(in: bounds, fraction: fraction)
                >= MenuBarGauge.fillHeight(in: bounds, fraction: fraction - 0.01))
        }
    }

    // MARK: - Contact sheet

    /// The fractions and tiers the sheet covers.
    private static let sheetFractions = [0.0, 0.25, 0.5, 0.75, 1.0]
    private static let sheetTiers: [GaugeTier] = [.calm, .busy, .alert]

    /// One backdrop per menu-bar appearance, plus the file prefix for its PNGs.
    private struct SheetVariant {
        let name: String
        let appearance: NSAppearance.Name
        /// The bar the glyph sits on — a plausible menu bar, not the app's paper.
        let bar: NSColor
    }

    private static let sheetVariants: [SheetVariant] = [
        SheetVariant(name: "light", appearance: .aqua, bar: NSColor(ledgerHex: 0xD9D6D0)),
        SheetVariant(name: "dark", appearance: .darkAqua, bar: NSColor(ledgerHex: 0x2A2723)),
    ]

    /// What the sheet calls each tier, in the hue the reader is looking for.
    private func tierName(_ tier: GaugeTier) -> String {
        switch tier {
        case .calm: "ink"
        case .busy: "amber"
        case .alert: "vermilion"
        }
    }

    /// Writes a bitmap as PNG.
    private func write(_ rep: NSBitmapImageRep, to url: URL) throws {
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    @MainActor
    private func drawLabel(_ text: String, at point: NSPoint, color: NSColor, centeredIn width: CGFloat? = nil) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: color,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        var x = point.x
        if let width { x += (width - string.size().width) / 2 }
        string.draw(at: NSPoint(x: x, y: point.y))
    }

    /// The 5 × 3 grid: fractions across, tiers down, each glyph drawn 4× on its bar.
    @MainActor
    private func grid(variant: SheetVariant) throws -> NSBitmapImageRep {
        let cell: CGFloat = 64                       // a 16 pt glyph at 4×
        let gap: CGFloat = 12
        let rowLabel: CGFloat = 96
        let labelRow: CGFloat = 26
        let pad: CGFloat = 16
        let cols = CGFloat(Self.sheetFractions.count)
        let rows = CGFloat(Self.sheetTiers.count)
        let width = pad + rowLabel + cols * cell + (cols - 1) * gap + pad
        let height = pad + rows * cell + (rows - 1) * gap + labelRow + pad
        let oversample: CGFloat = 2
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * oversample), pixelsHigh: Int(height * oversample),
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = NSSize(width: width, height: height)
        let appearance = try #require(NSAppearance(named: variant.appearance))
        let ink = srgb(Ledger.inkNS, in: variant.appearance) ?? .labelColor
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            variant.bar.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()

            for (row, tier) in Self.sheetTiers.enumerated() {
                // Rows run top down; the context is not flipped, so count from the ceiling.
                let y = height - pad - cell - CGFloat(row) * (cell + gap)
                drawLabel(tierName(tier), at: NSPoint(x: pad, y: y + cell / 2 - 7), color: ink)
                for (col, fraction) in Self.sheetFractions.enumerated() {
                    let x = pad + rowLabel + CGFloat(col) * (cell + gap)
                    MenuBarGauge.image(fraction: fraction, tier: tier)
                        .draw(in: NSRect(x: x, y: y, width: cell, height: cell))
                }
            }
            for (col, fraction) in Self.sheetFractions.enumerated() {
                let x = pad + rowLabel + CGFloat(col) * (cell + gap)
                drawLabel(
                    "\(Int(fraction * 100))%",
                    at: NSPoint(x: x, y: pad - 8),
                    color: ink,
                    centeredIn: cell
                )
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// The visual check the feature pass asked for: 5 fractions × 3 tiers × 2 appearances,
    /// written to `.build/gauge-check/` as one PNG each plus a contact sheet per appearance,
    /// and asserted pixel by pixel so "distinct, half-full, slot intact, nothing clipped" is
    /// a fact rather than an impression.
    @Test("the contact sheet: every step is distinct, half reads as half, nothing clips")
    @MainActor
    func contactSheet() throws {
        let scale = 4
        let bounds = NSRect(x: 0, y: 0, width: MenuBarGauge.side, height: MenuBarGauge.side)
        let tank = MenuBarGauge.pathRect(in: bounds)
        let out = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/StorageWatchTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent(".build/gauge-check", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        var written: [URL] = []
        for variant in Self.sheetVariants {
            for tier in Self.sheetTiers {
                var painted: [Int] = []
                var heights: [Double] = []
                for fraction in Self.sheetFractions {
                    let rep = try render(fraction: fraction, tier: tier, in: variant.appearance, scale: scale)
                    let url = out.appendingPathComponent(
                        "\(variant.name)-\(tier.label)-\(String(format: "%.2f", fraction)).png"
                    )
                    try write(rep, to: url)
                    written.append(url)

                    // Nothing clipped: the outermost row and column of the box are untouched.
                    #expect(try borderInk(fraction: fraction, tier: tier, in: variant.appearance, scale: scale) == 0,
                        "\(tier) at \(fraction) touches the edge of the glyph in \(variant.name)")

                    // The slot reads at every level, including a full tank: the fill stops
                    // short of it instead of drowning it.
                    #expect(try slotReads(fraction: fraction, tier: tier, in: variant.appearance, scale: scale),
                        "\(tier) at \(fraction) loses its platter slot in \(variant.name)")

                    // The fill is bottom-up: its top is the tank floor plus the used share,
                    // floored at the minimum band.
                    let top = try fillTop(fraction: fraction, tier: tier, in: variant.appearance, scale: scale)
                    #expect((top == nil) == (fraction == 0), "\(tier) at \(fraction) must \(fraction == 0 ? "be empty" : "show ink") in \(variant.name)")
                    let height = top ?? 0
                    heights.append(height)
                    let expected = fraction == 0 ? 0 : tank.minY + max(tank.height * CGFloat(fraction), MenuBarGauge.minFillHeight)
                    let bandLow = MenuBarGauge.slotY(in: bounds) - MenuBarGauge.slotBand / 2
                    let bandHigh = MenuBarGauge.slotY(in: bounds) + MenuBarGauge.slotBand / 2
                    if expected > bandLow, expected < bandHigh {
                        // The fill ends behind the slot's clearance, so the probe can only
                        // say it reached the slot — which is what the clearance is for.
                        #expect(height >= bandLow - 0.4,
                            "\(tier) at \(fraction) stops below the slot at \(height) pt (\(variant.name))")
                    } else {
                        #expect(abs(height - expected) <= 0.75,
                            "\(tier) at \(fraction) fills to \(height) pt, not \(expected) pt (\(variant.name))")
                    }

                    var covered = 0
                    for y in 0..<rep.pixelsHigh {
                        for x in 0..<rep.pixelsWide {
                            if rep.colorAt(x: x, y: y)?.alphaComponent ?? 0 > 0 { covered += 1 }
                        }
                    }
                    painted.append(covered)
                }

                // A barely-used disk still shows the minimum band, not a vanishing sliver.
                let sliver = try fillTop(fraction: 0.02, tier: tier, in: variant.appearance, scale: scale)
                #expect(sliver != nil, "2 % must not read as empty in \(variant.name)")
                #expect((sliver ?? 0) - tank.minY >= MenuBarGauge.minFillHeight - 0.4)

                // Every step is visually distinct, and 0 % and 100 % are not close.
                for index in 1..<painted.count {
                    #expect(painted[index] > painted[index - 1], "\(tier) \(Self.sheetFractions[index]) must add ink in \(variant.name)")
                    #expect(heights[index] > heights[index - 1], "\(tier) \(Self.sheetFractions[index]) must fill higher in \(variant.name)")
                }
                let emptyTank = try #require(painted.first)
                let fullTank = try #require(painted.last)
                #expect(fullTank - emptyTank > 400,
                        "a full tank and an empty one are far apart in \(variant.name)")                // Half is half: the 50 % column tops out at the middle of the tank.
                #expect(abs(heights[2] - (tank.minY + tank.height / 2)) <= 0.75,
                        "50 % must read as half-full in \(variant.name)")
            }

            let sheet = try grid(variant: variant)
            let url = out.appendingPathComponent("contact-\(variant.name).png")
            try write(sheet, to: url)
            written.append(url)
        }

        #expect(written.count == Self.sheetVariants.count * (Self.sheetTiers.count * Self.sheetFractions.count + 1))
        for url in written {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = try #require(attributes[.size] as? Int)
            #expect(size > 0, "\(url.lastPathComponent) is empty")
        }
    }

    // MARK: - Bar

    /// The fractions the bar sheet covers: 0 / 5 / 25 / 50 / 75 / 100 % used.
    private static let barFractions = [0.0, 0.05, 0.25, 0.5, 0.75, 1.0]

    /// The free space the sheet prints: 41.5 GB, which the bar shows as `41 GB`.
    private static let sheetFree: Int64 = 41_500_000_000

    /// The bar glyph's box, in points.
    private var barBounds: NSRect {
        NSRect(x: 0, y: 0, width: MenuBarGauge.barWidth, height: MenuBarGauge.barHeight)
    }

    @Test("the bar is a slim 18 × 6 pt meter with a hairline track and a fill band inside it")
    func barGeometry() {
        let bounds = barBounds
        let track = MenuBarGauge.barTrackRect(in: bounds)
        let interior = MenuBarGauge.barFillRect(in: bounds)

        // 18 × 6 pt — slim on purpose: the digits beside it carry the detail, the meter only
        // has to read as a proportion.
        #expect(MenuBarGauge.barWidth == 18 && MenuBarGauge.barHeight == 6)
        #expect(MenuBarGauge.barWidth > MenuBarGauge.barHeight)
        // The 1 pt hairline is stroked on a centreline inset from the box, so the inked shape
        // never reaches the edge — the same discipline as the cylinder's silhouette.
        #expect(MenuBarGauge.barLineWidth == 1)
        #expect(track.width == MenuBarGauge.barWidth - 2 * (MenuBarGauge.barAir + MenuBarGauge.barLineWidth / 2))
        #expect(track.height == MenuBarGauge.barHeight - 2 * (MenuBarGauge.barAir + MenuBarGauge.barLineWidth / 2))
        #expect(track.midX == bounds.midX && track.midY == bounds.midY)
        let inked = track.insetBy(dx: -MenuBarGauge.barLineWidth / 2, dy: -MenuBarGauge.barLineWidth / 2)
        #expect(inked.minX > bounds.minX && inked.maxX < bounds.maxX)
        #expect(inked.minY > bounds.minY && inked.maxY < bounds.maxY)
        #expect(MenuBarGauge.barTrack(in: bounds).bounds == track)
        #expect(MenuBarGauge.barPathCorner > 0)
        // The fill is inset 1 pt on every side — to the hairline's centreline — and the track
        // is stroked after it, so the hairline always reads as the whole capacity.
        #expect(MenuBarGauge.barFillInset == 1)
        #expect(interior == track)
        #expect(interior.width == 16 && interior.height == 4)
        // The fill's edge lands on the hairline's centreline, not past it: the stroke is laid
        // over the seam, so the ink never squares off the track's ends.
        #expect(interior.minX == track.minX && interior.maxX == track.maxX)
        #expect(interior.minY == track.minY && interior.maxY == track.maxY)
        #expect(interior.minX >= bounds.minX + MenuBarGauge.barAir)
        #expect(interior.maxX <= bounds.maxX - MenuBarGauge.barAir)
        // The fill's corners nest inside the track's, and the nub fits in the band.
        #expect(MenuBarGauge.barFillCorner <= MenuBarGauge.barPathCorner)
        #expect(MenuBarGauge.barMinFillWidth == 1.5)
        #expect(MenuBarGauge.barMinFillWidth < interior.width)
    }

    @Test("the bar fills left to right, with a 1.5 pt nub for a share too small to see")
    func barFillMapping() {
        let bounds = barBounds
        let interior = MenuBarGauge.barFillRect(in: bounds)
        // Empty is empty, and nothing unrepresentable leaks through as a full bar.
        #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: 0) == 0)
        #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: -1) == 0)
        #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: .nan) == 0)
        #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: .infinity) == 0)
        // A sliver of a percent still renders the nub, never a vanishing hairline.
        #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: 0.001) == MenuBarGauge.barMinFillWidth)
        #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: 0.05) == MenuBarGauge.barMinFillWidth)
        // Past the floor the width is the used share of the band, and it never overflows.
        #expect(abs(MenuBarGauge.barFillWidth(in: bounds, fraction: 0.5) - interior.width / 2) < 0.001)
        #expect(abs(MenuBarGauge.barFillWidth(in: bounds, fraction: 0.75) - interior.width * 0.75) < 0.001)
        #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: 1) == interior.width)
        #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: 7) == interior.width)
        // Monotonic, nub included.
        for step in 1...100 {
            let fraction = Double(step) / 100
            #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: fraction)
                >= MenuBarGauge.barFillWidth(in: bounds, fraction: fraction - 0.01))
        }
    }

    @Test("the bar borrows the tier decision and the shared fraction mapping")
    func barReusesThePureFunctions() {
        let bounds = barBounds
        let interior = MenuBarGauge.barFillRect(in: bounds)
        // The width is the shared `fillFraction` applied to the band, floored at the nub.
        for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let share = MenuBarGauge.fillFraction(usedFraction: fraction)
            let want: CGFloat = share == 0 ? 0
                : max(interior.width * CGFloat(share), MenuBarGauge.barMinFillWidth)
            #expect(MenuBarGauge.barFillWidth(in: bounds, fraction: fraction) == want)
        }
        // The tier is the same decision the cylinder and the tooltip use, and the bar paints
        // that tier's own colour token.
        let free: Int64 = 25 * gb
        let total: Int64 = 100 * gb
        let tier = MenuBarGauge.tier(free: free, total: total, thresholdBytes: 0)
        #expect(tier == .busy)
        let image = MenuBarGauge.barImage(
            fraction: MenuBarGauge.usedFraction(free: free, total: total),
            tier: tier
        )
        #expect(image.accessibilityDescription?.contains("75% used") == true)
        #expect(image.accessibilityDescription?.contains(tier.label) == true)
        // The bar's text is the whole-gigabyte figure with the separator gap added.
        #expect(MenuBarGauge.barText(free: free) == " " + MenuBarGauge.barFigure(free: free))
        #expect(MenuBarGauge.barText(free: free) == " 25 GB")
    }

    @Test("the bar's figure is whole gigabytes, floored — never rounded up")
    func barFigureIsInteger() {
        // The feature pass's example: 41.5 GB free prints as `41 GB`.
        #expect(MenuBarGauge.barFigure(free: 41_500_000_000) == "41 GB")
        #expect(MenuBarGauge.barText(free: 41_500_000_000) == " 41 GB")
        // Floored, not rounded: the meter must not promise room it has not got.
        #expect(MenuBarGauge.barFigure(free: 41_499_999_999) == "41 GB")
        #expect(MenuBarGauge.barFigure(free: 41_999_999_999) == "41 GB")
        #expect(MenuBarGauge.barFigure(free: 42_000_000_000) == "42 GB")
        // No "free" word, no decimals, no percent — the bar carries the used share, so the
        // digits only ever say how much room is left.
        let text = MenuBarGauge.barFigure(free: 41_500_000_000)
        #expect(!text.lowercased().contains("free"))
        #expect(!text.contains("."))
        #expect(!text.contains("%"))
        // The unit ladder still steps, so a nearly-full disk is not shown as `0 GB`.
        #expect(MenuBarGauge.barFigure(free: 999_000_000) == "999 MB")
        #expect(MenuBarGauge.barFigure(free: 512 * 1_000_000) == "512 MB")
        #expect(MenuBarGauge.barFigure(free: 2_400_000_000_000) == "2 TB")
        #expect(MenuBarGauge.barFigure(free: 0) == "0 B")
        #expect(MenuBarGauge.barFigure(free: -1) == "0 B")
        // It is ByteFormat's own integer figure, so it can never disagree with the app's other
        // byte strings — and the precise figure the tooltip uses is untouched.
        #expect(ByteFormat.wholeString(41_500_000_000) == "41 GB")
        #expect(ByteFormat.string(41_500_000_000) == "41.5 GB")
    }

    @Test("the whole title is the glyph plus `41 GB` — about half the width it was")
    @MainActor
    func barTitleWidthMath() {
        let free: Int64 = 41_500_000_000
        let digits = NSAttributedString(
            string: MenuBarGauge.barFigure(free: free),
            attributes: [.font: MenuBarGauge.menuFont]
        ).size().width
        // The target the pass asked for: an ~18 pt glyph plus `41 GB` lands at 55–60 pt.
        #expect(MenuBarGauge.barWidth + digits >= 55)
        #expect(MenuBarGauge.barWidth + digits <= 60)
        // With the separator gap the drawn title is still under 70 pt — and less than half
        // the v1 composition (28 pt glyph + ` 312.0 GB free`).
        let whole = MenuBarGauge.barTitleWidth(free: free)
        #expect(whole < 70)
        let before = 28 + NSAttributedString(
            string: " 312.0 GB free",
            attributes: [.font: MenuBarGauge.menuFont]
        ).size().width
        #expect(whole * 2 < before)
        // A three-digit figure costs one more character, not the layout.
        #expect(MenuBarGauge.barTitleWidth(free: 999_000_000_000) < 78)
    }

    @Test("the bar glyph is an 18 × 6 non-template image that paints its tier colour", arguments: [
        GaugeTier.calm, .busy, .alert,
    ])
    @MainActor
    func barGlyph(tier: GaugeTier) throws {
        let image = MenuBarGauge.barImage(fraction: 0.75, tier: tier)
        #expect(image.size == NSSize(width: MenuBarGauge.barWidth, height: MenuBarGauge.barHeight))
        // A template image is flattened to the label colour, which would drop the tier.
        #expect(!image.isTemplate)
        #expect(image.accessibilityDescription?.contains("75% used") == true)

        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let want = try #require(srgb(tier.arcColor, in: name))
            let rep = try renderBar(fraction: 0.75, tier: tier, in: name, scale: 2)
            #expect(barPainted(rep) > 150, "\(tier) must cover pixels of the bar in \(name.rawValue)")
            // Three quarters of a 16 pt band is 12 pt of ink in the tier's own colour; the
            // rest of the band is not.
            #expect(barInk(rep, x: 6, y: 3, want: want, scale: 2), "\(tier) at 75% must be inked in \(name.rawValue)")
            #expect(barInk(rep, x: 12, y: 3, want: want, scale: 2), "\(tier) at 75% must fill to 12 pt in \(name.rawValue)")
            #expect(!barInk(rep, x: 15, y: 3, want: want, scale: 2), "\(tier) at 75% must stop short in \(name.rawValue)")
        }
    }

    @Test("only the fill carries the tier: the track and the digits stay neutral", arguments: [
        GaugeTier.calm, .busy, .alert,
    ])
    @MainActor
    func barColours(tier: GaugeTier) throws {
        let bounds = barBounds
        // The two neutral tokens take no tier argument at all, so there is no path from the
        // pressure to the track or to the text.
        #expect(srgb(MenuBarGauge.barTrackColor, in: .aqua) == srgb(MenuBarGauge.trackNS, in: .aqua))
        #expect(srgb(MenuBarGauge.barTitleColor, in: .aqua) == srgb(NSColor.labelColor, in: .aqua))
        #expect(srgb(MenuBarGauge.barTitleColor, in: .darkAqua) == srgb(NSColor.labelColor, in: .darkAqua))
        // The track follows the menu bar, not the pressure.
        #expect(srgb(MenuBarGauge.barTrackColor, in: .aqua) != srgb(MenuBarGauge.barTrackColor, in: .darkAqua))
        // And neither neutral token is any pressure tier's hue.
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            for hot in [GaugeTier.busy, .alert] {
                #expect(srgb(MenuBarGauge.barTrackColor, in: name) != srgb(hot.arcColor, in: name))
                #expect(srgb(MenuBarGauge.barTitleColor, in: name) != srgb(hot.arcColor, in: name))
            }
        }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            // Probed on the top hairline of an empty bar, where no fill can ever reach: the ink
            // there is the neutral track at every tier — the hue shift that used to take the
            // whole title at alert is gone.
            let top = bounds.maxY - MenuBarGauge.barAir - MenuBarGauge.barLineWidth / 2
            let track = try #require(srgb(MenuBarGauge.barTrackColor, in: name))
            let empty = try renderBar(fraction: 0, tier: tier, in: name, scale: 4)
            #expect(barPixel(empty, x: bounds.midX, y: top, is: track, scale: 4),
                "\(tier) must keep the track neutral in \(name.rawValue)")
            if tier != .calm {
                #expect(!barInk(empty, x: bounds.midX, y: top, want: tier.arcColor, scale: 4),
                    "\(tier) must not tint the track in \(name.rawValue)")
            }
            // The fill is where the tier lives: a full bar is the tier's own hue, opaque.
            let full = try renderBar(fraction: 1, tier: tier, in: name, scale: 4)
            #expect(barInk(full, x: bounds.midX, y: bounds.midY, want: try #require(srgb(tier.arcColor, in: name)), scale: 4),
                "\(tier) must paint the fill in \(name.rawValue)")
        }
        // The digits: the menu bar's own label colour, whatever the glyph is doing.
        let title = MenuBarGauge.barTitle(free: 41_500_000_000)
        #expect(title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            == MenuBarGauge.barTitleColor)
    }

    @Test("the bar title is the whole-gigabyte figure in the menu bar's own label colour")
    @MainActor
    func barTitleString() {
        let free: Int64 = 41_500_000_000
        // ByteFormat's integer figure with the separator gap — no decimals, no "free" word.
        #expect(MenuBarGauge.barText(free: free) == " 41 GB")
        let title = MenuBarGauge.barTitle(free: free)
        #expect(title.string == " 41 GB")
        #expect(title.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == MenuBarGauge.menuFont)
        #expect(title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            == NSColor.labelColor)
        // Free space only — the bar carries the used share, so the digits do not repeat it.
        #expect(!title.string.contains("%"))
        #expect(!title.string.lowercased().contains("free"))
        // What the title drops, the tooltip and the dropdown keep: the precise figures.
        let total: Int64 = 460_000_000_000
        #expect(MenuBarGauge.usedPercent(free: free, total: total) == 91)
        #expect(MenuBarGauge.tooltip(free: free, total: total)
            == "41.5 GB free · 91% used · click for StorageWatch")
        #expect(MenuBarGauge.menuLine(free: free, total: total)
            == "41.5 GB free of 460.0 GB · 91% used")
    }

    @Test("the bar's redraw gate moves with the whole-gigabyte figure it prints")
    func barSignature() {
        let base = MenuBarGauge.signature(style: .bar, tier: .calm, percent: 9, freeText: "41 GB")
        #expect(base == MenuBarGauge.signature(style: .bar, tier: .calm, percent: 9, freeText: "41 GB"))
        // A gigabyte of drift changes what the title says, so it has to move the item.
        #expect(base != MenuBarGauge.signature(style: .bar, tier: .calm, percent: 9, freeText: "40 GB"))
        #expect(base != MenuBarGauge.signature(style: .bar, tier: .busy, percent: 9, freeText: "41 GB"))
        #expect(base != MenuBarGauge.signature(style: .bar, tier: .calm, percent: 10, freeText: "41 GB"))
        // The styles without digits are gated exactly as they were.
        #expect(MenuBarGauge.signature(style: .disk, tier: .calm, percent: 9)
            == MenuBarGauge.signature(style: .disk, tier: .calm, percent: 9, freeText: "40 GB"))
        #expect(MenuBarGauge.signature(style: .bar, tier: .calm, percent: 9, freeText: "41 GB")
            != MenuBarGauge.signature(style: .disk, tier: .calm, percent: 9, freeText: "41 GB"))
        // The gate is fed the figure the title prints, so sub-gigabyte noise stays invisible:
        // the same text, so no redraw.
        let free: Int64 = 41_500_000_000
        #expect(MenuBarGauge.barFigure(free: free)
            == MenuBarGauge.barFigure(free: free + 400_000_000))
        #expect(MenuBarGauge.barFigure(free: free)
            != MenuBarGauge.barFigure(free: free + 900_000_000))
    }

    // MARK: - Bar rendering helpers

    /// Paints the bar offscreen inside `appearanceName` at `scale` pixels per point and hands
    /// back the bitmap, so a test can probe a point, count pixels or write a PNG.
    @MainActor
    private func renderBar(fraction: Double, tier: GaugeTier, in appearanceName: NSAppearance.Name, scale: Int) throws -> NSBitmapImageRep {
        let wide = Int(MenuBarGauge.barWidth)
        let high = Int(MenuBarGauge.barHeight)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: wide * scale, pixelsHigh: high * scale,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        // `scale` px for an 18 × 6 pt image: the menu bar asks for 2x, the sheet is drawn at 4x.
        rep.size = NSSize(width: wide, height: high)
        let appearance = try #require(NSAppearance(named: appearanceName))
        let glyph = MenuBarGauge.barImage(fraction: fraction, tier: tier)
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            glyph.draw(in: NSRect(x: 0, y: 0, width: CGFloat(wide), height: CGFloat(high)))
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// True when the glyph point (x, y) — bottom-up, in the bar's own box — is the tier's
    /// colour at full opacity, so a draw that silently flattened to the label colour fails
    /// here rather than on a menu bar.
    private func barInk(_ rep: NSBitmapImageRep, x: CGFloat, y: CGFloat, want: NSColor, scale: Int) -> Bool {
        let col = Int(x * CGFloat(scale))
        // The glyph is drawn bottom-up, but a bitmap rep counts rows from the top.
        let row = rep.pixelsHigh - 1 - Int(y * CGFloat(scale))
        guard col >= 0, col < rep.pixelsWide, row >= 0, row < rep.pixelsHigh else { return false }
        guard let pixel = rep.colorAt(x: col, y: row) else { return false }
        return isTierInk(pixel, want)
    }

    /// Tier-coloured pixels along the band's centre line, held clear of the hairline and of
    /// the track's rounded ends — ink that can only be the fill. This is what makes "0 % is an
    /// empty track" checkable: the neutral hairline never answers for the tier's hue.
    private func barBandInk(_ rep: NSBitmapImageRep, want: NSColor) -> Int {
        let interior = MenuBarGauge.barFillRect(in: barBounds)
        let low = interior.minX + 1
        let high = interior.maxX - 1
        var count = 0
        for row in 0..<rep.pixelsHigh {
            let y = (CGFloat(rep.pixelsHigh - 1 - row) + 0.5) / CGFloat(rep.pixelsHigh) * MenuBarGauge.barHeight
            guard abs(y - interior.midY) <= 0.5 else { continue }
            for col in 0..<rep.pixelsWide {
                let x = (CGFloat(col) + 0.5) / CGFloat(rep.pixelsWide) * MenuBarGauge.barWidth
                guard x > low, x < high else { continue }
                if let pixel = rep.colorAt(x: col, y: row), isTierInk(pixel, want) { count += 1 }
            }
        }
        return count
    }

    /// Every pixel the glyph covers, fill and hairline alike.
    private func barPainted(_ rep: NSBitmapImageRep) -> Int {
        var count = 0
        for row in 0..<rep.pixelsHigh {
            for col in 0..<rep.pixelsWide {
                if rep.colorAt(x: col, y: row)?.alphaComponent ?? 0 > 0 { count += 1 }
            }
        }
        return count
    }

    /// Inked pixels on the outermost row and column of the render — anything above zero means
    /// the bar is clipped by its own box.
    private func barBorderInk(_ rep: NSBitmapImageRep) -> Int {
        var inked = 0
        for row in 0..<rep.pixelsHigh {
            for col in 0..<rep.pixelsWide {
                guard col == 0 || row == 0 || col == rep.pixelsWide - 1 || row == rep.pixelsHigh - 1 else { continue }
                if rep.colorAt(x: col, y: row)?.alphaComponent ?? 0 > 0 { inked += 1 }
            }
        }
        return inked
    }

    /// True when the glyph point (x, y) carries `want`'s RGB whatever its alpha — which is how
    /// the translucent neutral hairline is told apart from an opaque tier tint.
    private func barPixel(_ rep: NSBitmapImageRep, x: CGFloat, y: CGFloat, is want: NSColor, scale: Int) -> Bool {
        let col = Int(x * CGFloat(scale))
        let row = rep.pixelsHigh - 1 - Int(y * CGFloat(scale))
        guard col >= 0, col < rep.pixelsWide, row >= 0, row < rep.pixelsHigh,
              let pixel = rep.colorAt(x: col, y: row), pixel.alphaComponent > 0.3,
              let srgbPixel = pixel.usingColorSpace(.sRGB),
              let srgbWant = want.usingColorSpace(.sRGB) else { return false }
        var r = CGFloat(0), g = CGFloat(0), b = CGFloat(0), a = CGFloat(0)
        var wr = CGFloat(0), wg = CGFloat(0), wb = CGFloat(0), wa = CGFloat(0)
        srgbPixel.getRed(&r, green: &g, blue: &b, alpha: &a)
        srgbWant.getRed(&wr, green: &wg, blue: &wb, alpha: &wa)
        let tolerance: CGFloat = 8 / 255
        return abs(r - wr) <= tolerance && abs(g - wg) <= tolerance && abs(b - wb) <= tolerance
    }

    /// The mid-blue the composite row is drawn over — a colourful wallpaper, not a menu bar.
    private static let wallpaperBlue = NSColor(ledgerHex: 0x3E6FA8)

    /// `front` composited onto an opaque `back` in sRGB: what a translucent ink such as the
    /// label colour actually lands as on a coloured background.
    private func blended(_ front: NSColor, over back: NSColor) -> NSColor? {
        guard let f = front.usingColorSpace(.sRGB), let b = back.usingColorSpace(.sRGB) else { return nil }
        let a = f.alphaComponent
        return NSColor(
            srgbRed: f.redComponent * a + b.redComponent * (1 - a),
            green: f.greenComponent * a + b.greenComponent * (1 - a),
            blue: f.blueComponent * a + b.blueComponent * (1 - a),
            alpha: 1
        )
    }

    /// Draws the whole `Bar` title — the glyph and the digits beside it, flush against it, as
    /// the status item draws them — over an opaque `background` at `scale` pixels per point.
    @MainActor
    private func renderTitle(
        free: Int64,
        tier: GaugeTier,
        fraction: Double = 0.62,
        background: NSColor,
        in appearanceName: NSAppearance.Name,
        scale: Int
    ) throws -> NSBitmapImageRep {
        let title = MenuBarGauge.barTitle(free: free)
        let textSize = title.size()
        let wide = ceil(MenuBarGauge.barWidth + textSize.width)
        let high = ceil(max(MenuBarGauge.barHeight, textSize.height))
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(wide) * scale, pixelsHigh: Int(high) * scale,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = NSSize(width: wide, height: high)
        let appearance = try #require(NSAppearance(named: appearanceName))
        let glyph = MenuBarGauge.barImage(fraction: fraction, tier: tier)
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            background.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: wide, height: high)).fill()
            glyph.draw(in: NSRect(
                x: 0,
                y: (high - MenuBarGauge.barHeight) / 2,
                width: MenuBarGauge.barWidth,
                height: MenuBarGauge.barHeight
            ))
            title.draw(at: NSPoint(x: MenuBarGauge.barWidth, y: (high - textSize.height) / 2))
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// Pixels of a rendered title that carry `want` at full opacity, from `fromX` rightwards —
    /// so the digits can be counted separately from the glyph.
    private func titleInk(_ rep: NSBitmapImageRep, want: NSColor, scale: Int, fromX: CGFloat = 0) -> Int {
        guard let srgbWant = want.usingColorSpace(.sRGB) else { return 0 }
        let low = max(0, Int(fromX * CGFloat(scale)))
        var count = 0
        for row in 0..<rep.pixelsHigh {
            for col in low..<rep.pixelsWide {
                if let pixel = rep.colorAt(x: col, y: row), isTierInk(pixel, srgbWant) { count += 1 }
            }
        }
        return count
    }

    /// The 6 × 3 grid of bar glyphs, a strip underneath showing the whole title — glyph and
    /// digits — at each tier, and one row composited over a mid-blue background.
    @MainActor
    private func barGrid(variant: SheetVariant) throws -> NSBitmapImageRep {
        let cell = NSSize(width: MenuBarGauge.barWidth * 4, height: MenuBarGauge.barHeight * 4)
        let gap: CGFloat = 14
        let heading: CGFloat = 22
        let rowLabel: CGFloat = 96
        let labelRow: CGFloat = 26
        let titleRow: CGFloat = 30
        let blueRow: CGFloat = 52
        let pad: CGFloat = 16
        let cols = CGFloat(Self.barFractions.count)
        let rows = CGFloat(Self.sheetTiers.count)
        let gridHeight = rows * cell.height + (rows - 1) * gap
        let titles = rows * titleRow
        let width = pad + rowLabel + cols * cell.width + (cols - 1) * gap + pad
        let height = pad + gridHeight + labelRow + gap + heading + titles + gap + heading + blueRow + pad
        let oversample: CGFloat = 2
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * oversample), pixelsHigh: Int(height * oversample),
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = NSSize(width: width, height: height)
        let appearance = try #require(NSAppearance(named: variant.appearance))
        let ink = srgb(Ledger.inkNS, in: variant.appearance) ?? .labelColor
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            variant.bar.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()

            for (row, tier) in Self.sheetTiers.enumerated() {
                // Rows run top down; the context is not flipped, so count from the ceiling.
                let y = height - pad - cell.height - CGFloat(row) * (cell.height + gap)
                drawLabel(tierName(tier), at: NSPoint(x: pad, y: y + cell.height / 2 - 7), color: ink)
                for (col, fraction) in Self.barFractions.enumerated() {
                    let x = pad + rowLabel + CGFloat(col) * (cell.width + gap)
                    MenuBarGauge.barImage(fraction: fraction, tier: tier)
                        .draw(in: NSRect(x: x, y: y, width: cell.width, height: cell.height))
                }
            }
            let labels = height - pad - gridHeight - labelRow + 6
            for (col, fraction) in Self.barFractions.enumerated() {
                let x = pad + rowLabel + CGFloat(col) * (cell.width + gap)
                drawLabel("\(Int(fraction * 100))%", at: NSPoint(x: x, y: labels), color: ink, centeredIn: cell.width)
            }
            // The whole title at each tier: the glyph at 2× with the digits flush beside it,
            // exactly as the status item composes them. Only the fill moves hue down the
            // rows — the track and the digits are the same ink in all three.
            let stripTop = labels - gap - heading
            drawLabel("whole title (glyph 2×)", at: NSPoint(x: pad, y: stripTop + 4), color: ink)
            for (row, tier) in Self.sheetTiers.enumerated() {
                let y = stripTop - (CGFloat(row) + 1) * titleRow
                drawLabel(tierName(tier), at: NSPoint(x: pad, y: y + titleRow / 2 - 7), color: ink)
                drawTitle(tier: tier, at: pad + rowLabel, midY: y + titleRow / 2)
            }
            // One row composited over a mid-blue background — the wallpaper case the pass was
            // written for: the digits stay the menu bar's own label colour at every tier, so
            // the only thing that changes down the row is the fill inside the glyph.
            let blueTop = stripTop - titles - gap - heading
            drawLabel("on mid-blue (neutral text)", at: NSPoint(x: pad, y: blueTop + 4), color: ink)
            let strip = NSRect(x: pad, y: blueTop - blueRow, width: width - 2 * pad, height: blueRow)
            Self.wallpaperBlue.setFill()
            NSBezierPath(roundedRect: strip, xRadius: 4, yRadius: 4).fill()
            let slot = (strip.width - 32) / 3
            for (col, tier) in Self.sheetTiers.enumerated() {
                let x = strip.minX + 16 + CGFloat(col) * slot
                drawLabel(tierName(tier), at: NSPoint(x: x, y: strip.maxY - 16), color: ink)
                drawTitle(tier: tier, at: x, midY: strip.minY + 15)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// Draws the whole `Bar` title at a sheet position: the glyph at 2× and the digits flush
    /// against it, both centred on `midY` the way the status item centres them in the bar.
    @MainActor
    private func drawTitle(tier: GaugeTier, at x: CGFloat, midY: CGFloat) {
        let glyph = NSSize(width: MenuBarGauge.barWidth * 2, height: MenuBarGauge.barHeight * 2)
        MenuBarGauge.barImage(fraction: 0.62, tier: tier).draw(in: NSRect(
            x: x, y: midY - glyph.height / 2, width: glyph.width, height: glyph.height
        ))
        let title = MenuBarGauge.barTitle(free: Self.sheetFree)
        title.draw(at: NSPoint(x: x + glyph.width, y: midY - title.size().height / 2))
    }

    /// The visual check the feature pass asked for: 6 fractions × 3 tiers × 2 menu-bar
    /// appearances plus a mid-blue title composite per appearance, written to
    /// `.build/bar-check/` as one PNG each plus a contact sheet per appearance, and asserted
    /// pixel by pixel so "the nub is visible, half is half, the track and the digits stay
    /// neutral, nothing clips" is a fact rather than an impression.
    @Test("the bar contact sheet: nub visible, half is half, track and digits neutral, nothing clips")
    @MainActor
    func barContactSheet() throws {
        let scale = 4
        let bounds = barBounds
        let interior = MenuBarGauge.barFillRect(in: bounds)
        let out = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/StorageWatchTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent(".build/bar-check", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        var written: [URL] = []
        for variant in Self.sheetVariants {
            for tier in Self.sheetTiers {
                let want = try #require(srgb(tier.arcColor, in: variant.appearance))
                var painted: [Int] = []
                var widths: [CGFloat] = []

                for fraction in Self.barFractions {
                    let rep = try renderBar(fraction: fraction, tier: tier, in: variant.appearance, scale: scale)
                    let url = out.appendingPathComponent(
                        "\(variant.name)-\(tier.label)-\(String(format: "%.2f", fraction)).png"
                    )
                    try write(rep, to: url)
                    written.append(url)

                    // Nothing clipped: the outermost row and column of the box are untouched.
                    #expect(barBorderInk(rep) == 0,
                        "\(tier) at \(fraction) touches the edge of the glyph in \(variant.name)")

                    let width = MenuBarGauge.barFillWidth(in: bounds, fraction: fraction)
                    widths.append(width)
                    painted.append(barPainted(rep))

                    // On the band's centre line, ink can only be the fill — the hairline is
                    // held clear of it, and it never takes the tier's hue anyway.
                    let band = barBandInk(rep, want: want)
                    #expect((band > 0) == (width > 0),
                        "\(tier) at \(fraction) must \(width == 0 ? "be an empty track" : "show ink") in \(variant.name)")
                    guard width > 0 else { continue }

                    // The ink reaches the width the pure function promised, and stops there.
                    // The last probe stays inside the hairline's inner edge: at 100 % the fill
                    // ends under the stroke, which is drawn on top of it.
                    let hairlineInner = bounds.maxX - MenuBarGauge.barAir - MenuBarGauge.barLineWidth
                    #expect(barInk(rep, x: interior.minX + min(width, 1), y: interior.midY, want: want, scale: scale),
                        "\(tier) at \(fraction) has no ink at its left end in \(variant.name)")
                    #expect(barInk(rep, x: min(interior.minX + width - 0.4, hairlineInner - 0.1), y: interior.midY, want: want, scale: scale),
                        "\(tier) at \(fraction) stops short of \(width) pt in \(variant.name)")
                    let past = interior.minX + width + 1
                    if past < interior.maxX {
                        #expect(!barInk(rep, x: past, y: interior.midY, want: want, scale: scale),
                            "\(tier) at \(fraction) spills past its fill in \(variant.name)")
                    }
                }

                // A barely-used disk still shows the nub, not a vanishing sliver.
                let sliver = try renderBar(fraction: 0.02, tier: tier, in: variant.appearance, scale: scale)
                #expect(barBandInk(sliver, want: want) > 0, "2 % must not read as empty in \(variant.name)")
                #expect(barInk(sliver, x: interior.minX + MenuBarGauge.barMinFillWidth - 0.4, y: interior.midY, want: want, scale: scale),
                    "2 % must show the full nub in \(variant.name)")
                #expect(!barInk(sliver, x: interior.minX + MenuBarGauge.barMinFillWidth + 1, y: interior.midY, want: want, scale: scale),
                    "2 % must not spill past the nub in \(variant.name)")

                // Every step is visually distinct, and 0 % and 100 % are far apart.
                for index in 1..<painted.count {
                    #expect(painted[index] > painted[index - 1],
                        "\(tier) \(Self.barFractions[index]) must add ink in \(variant.name)")
                }
                #expect(widths.first == 0, "0 % must be an empty track in \(variant.name)")
                #expect(widths.last == interior.width, "100 % must fill the band in \(variant.name)")
                #expect(painted.last! - painted.first! > 200,
                    "a full bar and an empty one are far apart in \(variant.name)")
                // Half is half: the 50 % column fills half the band.
                #expect(abs(widths[3] - interior.width / 2) < 0.001,
                    "50 % must read as half-full in \(variant.name)")

                // The track never shifts hue: probed on the top hairline of an empty bar,
                // where no fill can reach, the ink is the neutral track at every tier.
                let empty = try renderBar(fraction: 0, tier: tier, in: variant.appearance, scale: scale)
                let top = bounds.maxY - MenuBarGauge.barAir - MenuBarGauge.barLineWidth / 2
                let neutral = try #require(srgb(MenuBarGauge.barTrackColor, in: variant.appearance))
                #expect(barPixel(empty, x: bounds.midX, y: top, is: neutral, scale: scale),
                    "\(tier) must leave the track neutral in \(variant.name)")
                if tier != .calm {
                    #expect(!barInk(empty, x: bounds.midX, y: top, want: want, scale: scale),
                        "\(tier) must not tint the track in \(variant.name)")
                }
            }

            // The composite the pass asked for: the whole title over a mid-blue background, at
            // every tier. The digits are the label colour composited onto the blue — never the
            // tier's hue — and the fill inside the glyph is where the pressure shows.
            let blue = Self.wallpaperBlue
            let digits = try #require(blended(srgb(MenuBarGauge.barTitleColor, in: variant.appearance) ?? .labelColor, over: blue))
            for tier in Self.sheetTiers {
                let rep = try renderTitle(
                    free: Self.sheetFree, tier: tier, background: blue,
                    in: variant.appearance, scale: scale
                )
                let url = out.appendingPathComponent("\(variant.name)-title-\(tier.label).png")
                try write(rep, to: url)
                written.append(url)

                // The digits are drawn, in the neutral ink, at every tier…
                #expect(titleInk(rep, want: digits, scale: scale, fromX: MenuBarGauge.barWidth) > 100,
                    "\(tier) in \(variant.name): the digits must be the label colour over blue")
                // …and nowhere to the right of the glyph is there a pixel of the tier's hue.
                if tier != .calm {
                    #expect(titleInk(rep, want: try #require(srgb(tier.arcColor, in: variant.appearance)), scale: scale, fromX: MenuBarGauge.barWidth) == 0,
                        "\(tier) in \(variant.name): the digits must never take the tier colour")
                }
                // The hue went where it belongs: inside the glyph, in the fill.
                #expect(titleInk(rep, want: try #require(srgb(tier.arcColor, in: variant.appearance)), scale: scale, fromX: 0)
                    > titleInk(rep, want: try #require(srgb(tier.arcColor, in: variant.appearance)), scale: scale, fromX: MenuBarGauge.barWidth),
                    "\(tier) in \(variant.name): the fill must carry the tier, not the text")
            }

            let sheet = try barGrid(variant: variant)
            let url = out.appendingPathComponent("contact-\(variant.name).png")
            try write(sheet, to: url)
            written.append(url)
        }

        #expect(written.count == Self.sheetVariants.count
            * (Self.sheetTiers.count * (Self.barFractions.count + 1) + 1))
        for url in written {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = try #require(attributes[.size] as? Int)
            #expect(size > 0, "\(url.lastPathComponent) is empty")
        }
    }

    // MARK: - Stack

    @Test("the stack's big line is whole gigabytes on their own — the unit is the other line")
    func stackFigureIsIntegerGigabytes() {
        // The feature pass's example: 41.5 GB free prints `41` over `GB free`.
        #expect(MenuBarGauge.stackFigure(free: 41_500_000_000) == "41")
        // Floored, never rounded up: a meter about free space must not promise room it has
        // not got.
        #expect(MenuBarGauge.stackFigure(free: 41_999_999_999) == "41")
        #expect(MenuBarGauge.stackFigure(free: 42_000_000_000) == "42")
        // Digits alone: no unit, no "free" word, no decimals, no percent. The caption
        // underneath carries the unit and the direction, so repeating either here would put
        // the same word on the menu bar twice.
        let text = MenuBarGauge.stackFigure(free: 41_500_000_000)
        #expect(!text.contains("."))
        #expect(!text.contains("%"))
        #expect(!text.lowercased().contains("gb"))
        #expect(!text.lowercased().contains("free"))
        // The figure never steps off the gigabyte ladder, because the line under it says
        // `GB free`: a nearly-full disk reads `0`, which is the truth at this resolution,
        // not `999 MB` wearing the wrong unit.
        #expect(MenuBarGauge.stackFigure(free: 999_000_000) == "0")
        #expect(MenuBarGauge.stackFigure(free: 512 * 1_000_000) == "0")
        #expect(MenuBarGauge.stackFigure(free: 0) == "0")
        #expect(MenuBarGauge.stackFigure(free: -1) == "0")
        #expect(MenuBarGauge.stackFigure(free: 5 * 1_000_000_000) == "5")
        #expect(MenuBarGauge.stackFigure(free: 128 * 1_000_000_000) == "128")
        #expect(MenuBarGauge.stackFigure(free: 512 * 1_000_000_000) == "512")
        #expect(MenuBarGauge.stackFigure(free: 2_400_000_000_000) == "2400")
        // It is ByteFormat's own gigabyte count, so it cannot disagree with the app's other
        // byte strings — and the precise figure the tooltip and the dropdown use is untouched.
        #expect(ByteFormat.wholeGigabytes(41_500_000_000) == "41")
        #expect(ByteFormat.string(41_500_000_000) == "41.5 GB")
        #expect(ByteFormat.wholeString(41_500_000_000) == "41 GB")
    }

    @Test("the stack's small line names the unit and the direction, once")
    func stackCaptionString() {
        #expect(MenuBarGauge.stackCaption == "GB free")
        // No descenders: the block is measured from each line's baseline up, so a `g` or a `p`
        // would hang out of the box the caption was sized in.
        #expect(MenuBarGauge.stackCaption.rangeOfCharacter(from: CharacterSet(charactersIn: "gjpqy")) == nil)
        // The caption is a constant, so the figure above it is the only thing that ever moves.
        #expect(!MenuBarGauge.stackCaption.contains("%"))
        #expect(!MenuBarGauge.stackCaption.contains("0"))
        // What the two lines drop, the tooltip and the dropdown keep: the precise figures.
        let free: Int64 = 41_500_000_000
        let total: Int64 = 460_000_000_000
        #expect(MenuBarGauge.tooltip(free: free, total: total)
            == "41.5 GB free · 91% used · click for StorageWatch")
        #expect(MenuBarGauge.menuLine(free: free, total: total)
            == "41.5 GB free of 460.0 GB · 91% used")
    }

    @Test("only the caption takes the tier: the figure is label ink always, and only alert tints")
    @MainActor
    func stackTierTintRule() {
        // The big line has no tier argument at all — there is no path from the pressure to it,
        // which is the whole point of tinting one line instead of the title.
        #expect(srgb(MenuBarGauge.stackNumberColor, in: .aqua) == srgb(NSColor.labelColor, in: .aqua))
        #expect(srgb(MenuBarGauge.stackNumberColor, in: .darkAqua) == srgb(NSColor.labelColor, in: .darkAqua))
        // At the calm tier the caption is the plain secondary ink: there is nothing to signal.
        #expect(MenuBarGauge.stackCaptionColor(for: .calm) == MenuBarGauge.stackCaptionInk)
        #expect(srgb(MenuBarGauge.stackCaptionInk, in: .aqua) == srgb(NSColor.secondaryLabelColor, in: .aqua))
        #expect(srgb(MenuBarGauge.stackCaptionInk, in: .darkAqua) == srgb(NSColor.secondaryLabelColor, in: .darkAqua))
        // The neutral caption is not any tier's hue, in either appearance — so "ink tier =
        // plain secondary" cannot be satisfied by an accident of the palette.
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            for tier in [GaugeTier.calm, .busy, .alert] {
                #expect(srgb(MenuBarGauge.stackCaptionInk, in: name) != srgb(tier.arcColor, in: name))
            }
        }
        // Amber no longer tints. The middle tier answers with exactly the calm tier's ink, in
        // both appearances: a 9 pt line of ochre is neither legible nor urgent, and the caption
        // is the style's only hue channel, so it is saved for the one tier that means it.
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            #expect(srgb(MenuBarGauge.stackCaptionColor(for: .busy), in: name)
                == srgb(MenuBarGauge.stackCaptionInk, in: name))
            #expect(srgb(MenuBarGauge.stackCaptionColor(for: .busy), in: name)
                != srgb(MenuBarGauge.amberNS, in: name))
            #expect(srgb(MenuBarGauge.stackCaptionColor(for: .busy), in: name)
                != srgb(GaugeTier.busy.arcColor, in: name))
        }
        // The rule is in the function's signature, not in a branch a caller can skip: the two
        // neutral tiers are the same answer, and only alert differs.
        #expect(MenuBarGauge.stackCaptionColor(for: .calm) == MenuBarGauge.stackCaptionColor(for: .busy))
        #expect(MenuBarGauge.stackCaptionColor(for: .busy) != MenuBarGauge.stackCaptionColor(for: .alert))
        // At alert the caption takes vermilion — the brighter dark-variant hue, in both
        // appearances, so it holds contrast on a coloured menu bar instead of going muddy there.
        #expect(srgb(MenuBarGauge.stackCaptionColor(for: .alert), in: .aqua)
            == srgb(MenuBarGauge.stackCaptionAlert, in: .aqua))
        #expect(srgb(MenuBarGauge.stackCaptionColor(for: .alert), in: .darkAqua)
            == srgb(MenuBarGauge.stackCaptionAlert, in: .darkAqua))
        // That hue is a fixed one: the same pixels in a light bar and a dark bar, and the lifted
        // step of the theme's accent rather than the light-mode #B3401F the window uses.
        #expect(srgb(MenuBarGauge.stackCaptionAlert, in: .aqua)
            == srgb(MenuBarGauge.stackCaptionAlert, in: .darkAqua))
        #expect(srgb(MenuBarGauge.stackCaptionAlert, in: .aqua)
            == srgb(NSColor(ledgerHex: 0xD9663F), in: .aqua))
        #expect(srgb(MenuBarGauge.stackCaptionAlert, in: .aqua) != srgb(Ledger.accentNS, in: .aqua))
        #expect(srgb(MenuBarGauge.stackCaptionAlert, in: .darkAqua) == srgb(Ledger.accentNS, in: .darkAqua))
        // It is opaque, so a wallpaper cannot show through the one pixel that matters.
        #expect(MenuBarGauge.stackCaptionAlert.usingColorSpace(.sRGB)?.alphaComponent == 1)
    }

    @Test("the stack box spends the whole status bar, and its width is the caption's")
    @MainActor
    func stackGeometry() {
        // The bar's whole 22 pt of height: nothing left over for the system to scale down, and
        // nothing left unused either — the pair is as tall as the room it is given.
        #expect(MenuBarGauge.stackBarThickness == 22)
        #expect(MenuBarGauge.stackHeight == 22)
        #expect(MenuBarGauge.stackHeight == MenuBarGauge.stackBarThickness)
        // The two lines: 13 pt bold over 9 pt, the small one letterspaced but less than before.
        #expect(MenuBarGauge.stackBigSize == 13)
        #expect(MenuBarGauge.stackSmallSize == 9)
        #expect(MenuBarGauge.stackBigSize > MenuBarGauge.stackSmallSize)
        #expect(MenuBarGauge.stackTracking > 0)
        // The tracking was cut for the bigger caption: at 9 pt the glyphs stand apart already,
        // and every point of it is a point of width the item pays for.
        #expect(MenuBarGauge.stackTracking < 0.8)
        #expect(MenuBarGauge.stackBigFont.pointSize == 13)
        #expect(MenuBarGauge.stackSmallFont.pointSize == 9)
        // One mono family for both, so the figure and its unit read as a single label.
        #expect(MenuBarGauge.stackBigFont.familyName == MenuBarGauge.stackSmallFont.familyName)
        // The block is the two lines of ink plus the gap between them, and it is the box less
        // the two insets — the vertical fit the sheet measures in pixels.
        let block = MenuBarGauge.stackBlockHeight
        #expect(abs(block
            - (MenuBarGauge.stackBigFont.capHeight + MenuBarGauge.stackGap + MenuBarGauge.stackSmallFont.capHeight)) < 0.001)
        #expect(block < MenuBarGauge.stackHeight)
        #expect(MenuBarGauge.stackInset == 1)
        #expect(abs(block - (MenuBarGauge.stackHeight - 2 * MenuBarGauge.stackInset)) < 0.001)
        // The gap is what the two insets leave behind, and it is room enough to breathe: the
        // lines never run together, and it is not an afterthought of the font's leading.
        #expect(MenuBarGauge.stackGap > 2)
        #expect(abs(MenuBarGauge.stackGap
            - (MenuBarGauge.stackHeight - 2 * MenuBarGauge.stackInset
                - MenuBarGauge.stackBigFont.capHeight - MenuBarGauge.stackSmallFont.capHeight)) < 0.001)
        let bounds = NSRect(x: 0, y: 0, width: MenuBarGauge.stackWidth(free: 41 * gb), height: MenuBarGauge.stackHeight)
        let big = MenuBarGauge.stackBigBaseline(in: bounds)
        let small = MenuBarGauge.stackSmallBaseline(in: bounds)
        // The figure sits above the caption, and the clear space between them is the gap the
        // block promises — not an accident of the font's internal leading.
        #expect(big > small)
        #expect(abs((big - small - MenuBarGauge.stackSmallFont.capHeight) - MenuBarGauge.stackGap) < 0.001)
        // Each line is pinned to its own edge of the bar: a point of air above the figure's cap
        // and a point below the caption's baseline, so the pair spends the whole height without
        // any of it touching an edge.
        let topAir = bounds.maxY - (big + MenuBarGauge.stackBigFont.capHeight)
        let bottomAir = small - bounds.minY
        #expect(abs(topAir - MenuBarGauge.stackInset) < 0.001)
        #expect(abs(bottomAir - MenuBarGauge.stackInset) < 0.001)
        #expect(abs(topAir - bottomAir) < 0.001)
        // Width: the caption is the wider line at every figure the sheet prints, so the box is
        // one steady width — the ~40 pt the pass asked for, and the 512 GB case inside 46.
        for gigabytes in [0, 5, 41, 128, 512] {
            let free = Int64(gigabytes) * gb
            let width = MenuBarGauge.stackWidth(free: free)
            #expect(width >= 40, "\(gigabytes) GB is too narrow at \(width) pt")
            #expect(width <= 46, "\(gigabytes) GB is too wide at \(width) pt")
            #expect(width == MenuBarGauge.stackWidth(free: 41 * gb), "\(gigabytes) GB must not resize the item")
            // Both lines fit the box with the air on each side still standing.
            let room = width - 2 * MenuBarGauge.stackAir
            #expect(MenuBarGauge.stackAdvance(
                MenuBarGauge.stackFigure(free: free),
                font: MenuBarGauge.stackBigFont
            ) <= room)
            #expect(MenuBarGauge.stackAdvance(
                MenuBarGauge.stackCaption,
                font: MenuBarGauge.stackSmallFont,
                tracking: MenuBarGauge.stackTracking
            ) <= room)
        }
        // The whole title is the image — no text is drawn beside it.
        #expect(MenuBarGauge.stackTitleWidth(free: 41 * gb) == MenuBarGauge.stackWidth(free: 41 * gb))
        // And it is narrower than the bar it replaces as the default.
        #expect(MenuBarGauge.stackTitleWidth(free: 41 * gb) < MenuBarGauge.barTitleWidth(free: 41 * gb))
    }

    @Test("the stack image is one non-template title that says the figure out loud", arguments: [
        GaugeTier.calm, .busy, .alert,
    ])
    @MainActor
    func stackImageIsDrawn(tier: GaugeTier) throws {
        let free: Int64 = 41 * gb
        let image = MenuBarGauge.stackImage(free: free, tier: tier)
        #expect(image.size == NSSize(
            width: MenuBarGauge.stackWidth(free: free),
            height: MenuBarGauge.stackHeight
        ))
        // A template image is flattened to a single ink, which would drop the caption's tint.
        #expect(!image.isTemplate)
        #expect(image.accessibilityDescription?.contains("41 gigabytes free") == true)
        #expect(image.accessibilityDescription?.contains(tier.label) == true)
        // The draw lays real pixels in both appearances — the dynamic inks resolve, they do
        // not vanish into the plate.
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let rep = try renderStack(free: free, tier: tier, background: nil, in: name, scale: 4)
            #expect(stackPainted(rep) > 500, "\(tier) must cover pixels of the stack in \(name.rawValue)")
        }
    }

    @Test("the stack's redraw gate moves with the figure it prints")
    func stackSignature() {
        let base = MenuBarGauge.signature(style: .stack, tier: .calm, percent: 9, freeText: "41")
        #expect(base == MenuBarGauge.signature(style: .stack, tier: .calm, percent: 9, freeText: "41"))
        // A gigabyte of drift changes what the title says, so it has to move the item.
        #expect(base != MenuBarGauge.signature(style: .stack, tier: .calm, percent: 9, freeText: "40"))
        #expect(base != MenuBarGauge.signature(style: .stack, tier: .busy, percent: 9, freeText: "41"))
        #expect(base != MenuBarGauge.signature(style: .stack, tier: .calm, percent: 10, freeText: "41"))
        // The stack and the bar print different strings for the same disk, so they never share
        // a signature: switching style is always a redraw.
        #expect(MenuBarGauge.signature(style: .stack, tier: .calm, percent: 9, freeText: "41")
            != MenuBarGauge.signature(style: .bar, tier: .calm, percent: 9, freeText: "41 GB"))
        // The styles without digits are gated exactly as they were.
        #expect(MenuBarGauge.signature(style: .disk, tier: .calm, percent: 9)
            == MenuBarGauge.signature(style: .disk, tier: .calm, percent: 9, freeText: "41"))
        // The gate is fed the figure the big line prints, so sub-gigabyte noise stays invisible.
        let free: Int64 = 41_500_000_000
        #expect(MenuBarGauge.stackFigure(free: free)
            == MenuBarGauge.stackFigure(free: free + 400_000_000))
        #expect(MenuBarGauge.stackFigure(free: free)
            != MenuBarGauge.stackFigure(free: free + 900_000_000))
    }

    // MARK: - Stack rendering helpers

    /// The free-space figures the stack sheet prints: 0, 5, 41, 128, 512 GB.
    private static let stackFrees: [Int64] = [0, 5, 41, 128, 512].map { Int64($0) * 1_000_000_000 }

    /// The box one figure is drawn in.
    private func stackBounds(free: Int64) -> NSRect {
        NSRect(x: 0, y: 0, width: MenuBarGauge.stackWidth(free: free), height: MenuBarGauge.stackHeight)
    }

    /// Paints the stack title offscreen inside `appearanceName` at `scale` pixels per point,
    /// over an opaque `background` — or on a transparent plate, for the probes that read the
    /// ink's own coverage.
    @MainActor
    private func renderStack(
        free: Int64,
        tier: GaugeTier,
        background: NSColor?,
        in appearanceName: NSAppearance.Name,
        scale: Int
    ) throws -> NSBitmapImageRep {
        let image = MenuBarGauge.stackImage(free: free, tier: tier)
        let wide = Int(image.size.width)
        let high = Int(image.size.height)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: wide * scale, pixelsHigh: high * scale,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        // `scale` px for a 38 × 20 pt title: the menu bar asks for 2x, the sheet is drawn at 4x.
        rep.size = image.size
        let appearance = try #require(NSAppearance(named: appearanceName))
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            if let background {
                background.setFill()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: CGFloat(wide), height: CGFloat(high))).fill()
            }
            image.draw(in: NSRect(x: 0, y: 0, width: image.size.width, height: image.size.height))
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// Every pixel the title covers on a transparent plate.
    private func stackPainted(_ rep: NSBitmapImageRep) -> Int {
        var count = 0
        for row in 0..<rep.pixelsHigh {
            for col in 0..<rep.pixelsWide {
                if rep.colorAt(x: col, y: row)?.alphaComponent ?? 0 > 0 { count += 1 }
            }
        }
        return count
    }

    /// Inked pixels on one row of the render — the top and bottom rows are how "the block fits
    /// its box, nothing clipped" is measured.
    private func stackRowInk(_ rep: NSBitmapImageRep, row: Int) -> Int {
        guard row >= 0, row < rep.pixelsHigh else { return 0 }
        var count = 0
        for col in 0..<rep.pixelsWide {
            if rep.colorAt(x: col, y: row)?.alphaComponent ?? 0 > 0 { count += 1 }
        }
        return count
    }

    /// Inked pixels on one column of the render — the same question, asked sideways.
    private func stackColumnInk(_ rep: NSBitmapImageRep, col: Int) -> Int {
        guard col >= 0, col < rep.pixelsWide else { return 0 }
        var count = 0
        for row in 0..<rep.pixelsHigh {
            if rep.colorAt(x: col, y: row)?.alphaComponent ?? 0 > 0 { count += 1 }
        }
        return count
    }

    /// The rows that carry ink, counted from the top of the bitmap, between the box's bottom-up
    /// y-coordinates `low` and `high`. This is how a line of text is asked where it landed: the
    /// context is not flipped, so a row index is a height measured from the ceiling.
    private func stackInkRows(_ rep: NSBitmapImageRep, low: CGFloat, high: CGFloat, scale: Int) -> [Int] {
        var rows: [Int] = []
        for row in 0..<rep.pixelsHigh {
            let y = (CGFloat(rep.pixelsHigh - row) - 0.5) / CGFloat(scale)
            guard y > low, y <= high else { continue }
            if stackRowInk(rep, row: row) > 0 { rows.append(row) }
        }
        return rows
    }

    /// Pixels between `low` and `high` that carry `want` at full opacity — how the caption's
    /// tint is told apart from the figure's ink, and both from the plate they were drawn on.
    private func stackBandInk(_ rep: NSBitmapImageRep, want: NSColor, low: CGFloat, high: CGFloat, scale: Int) -> Int {
        guard let srgbWant = want.usingColorSpace(.sRGB) else { return 0 }
        var count = 0
        for row in 0..<rep.pixelsHigh {
            let y = (CGFloat(rep.pixelsHigh - row) - 0.5) / CGFloat(scale)
            guard y > low, y <= high else { continue }
            for col in 0..<rep.pixelsWide {
                if let pixel = rep.colorAt(x: col, y: row), isTierInk(pixel, srgbWant) { count += 1 }
            }
        }
        return count
    }

    /// The stack sheet: 3 tiers × 5 figures on the menu bar's own strip, the same grid again
    /// over a mid-blue strip, and the caption's rule written where the reader looks for it.
    @MainActor
    private func stackGrid(variant: SheetVariant) throws -> NSBitmapImageRep {
        let cell = NSSize(width: MenuBarGauge.stackWidth(free: 41 * gb) * 2, height: MenuBarGauge.stackHeight * 2)
        let gap: CGFloat = 12
        let heading: CGFloat = 24
        let rowLabel: CGFloat = 96
        let colLabel: CGFloat = 22
        let pad: CGFloat = 16
        let stripPad: CGFloat = 10
        let cols = CGFloat(Self.stackFrees.count)
        let rows = CGFloat(Self.sheetTiers.count)
        let gridHeight = rows * cell.height + (rows - 1) * gap
        let width = pad + rowLabel + cols * cell.width + (cols - 1) * gap + pad
        // One column of bands, top to bottom: the menu bar's heading, its grid, the figures it
        // printed, a gap, the blue strip's heading, and the same grid again inside the strip.
        let height = pad + heading + gap + gridHeight + colLabel + gap + heading
            + 2 * stripPad + gridHeight + pad
        let oversample: CGFloat = 2
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * oversample), pixelsHigh: Int(height * oversample),
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = NSSize(width: width, height: height)
        let appearance = try #require(NSAppearance(named: variant.appearance))
        let ink = srgb(Ledger.inkNS, in: variant.appearance) ?? .labelColor
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            variant.bar.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()

            // The menu-bar strip: the page itself is the bar, so the glyphs sit on the same
            // ink the status item would give them.
            let head1 = height - pad - heading
            drawLabel("on the menu bar", at: NSPoint(x: pad, y: head1 + 5), color: ink)
            let grid1 = head1 - gap
            for (row, tier) in Self.sheetTiers.enumerated() {
                // Rows run top down; the context is not flipped, so count from the ceiling.
                let y = grid1 - (CGFloat(row) + 1) * cell.height - CGFloat(row) * gap
                drawLabel(tierName(tier), at: NSPoint(x: pad, y: y + cell.height / 2 - 7), color: ink)
                for (col, free) in Self.stackFrees.enumerated() {
                    let x = pad + rowLabel + CGFloat(col) * (cell.width + gap)
                    MenuBarGauge.stackImage(free: free, tier: tier)
                        .draw(in: NSRect(x: x, y: y, width: cell.width, height: cell.height))
                }
            }
            let labels = grid1 - gridHeight - colLabel + 5
            for (col, free) in Self.stackFrees.enumerated() {
                let x = pad + rowLabel + CGFloat(col) * (cell.width + gap)
                drawLabel(MenuBarGauge.stackFigure(free: free), at: NSPoint(x: x, y: labels), color: ink, centeredIn: cell.width)
            }

            // The mid-blue strip: the wallpaper case, in the same columns. The figure is the
            // label colour composited onto the blue at every tier; only the caption moves hue.
            let head2 = grid1 - gridHeight - colLabel - gap - heading
            drawLabel("on mid-blue (only the caption is tinted, only at alert)", at: NSPoint(x: pad, y: head2 + 5), color: ink)
            let strip = NSRect(
                x: pad,
                y: head2 - gridHeight - 2 * stripPad,
                width: width - 2 * pad,
                height: gridHeight + 2 * stripPad
            )
            Self.wallpaperBlue.setFill()
            NSBezierPath(roundedRect: strip, xRadius: 4, yRadius: 4).fill()
            for (row, tier) in Self.sheetTiers.enumerated() {
                let y = strip.maxY - stripPad - (CGFloat(row) + 1) * cell.height - CGFloat(row) * gap
                drawLabel(tierName(tier), at: NSPoint(x: strip.minX + 8, y: y + cell.height / 2 - 7), color: ink)
                for (col, free) in Self.stackFrees.enumerated() {
                    let x = pad + rowLabel + CGFloat(col) * (cell.width + gap)
                    MenuBarGauge.stackImage(free: free, tier: tier)
                        .draw(in: NSRect(x: x, y: y, width: cell.width, height: cell.height))
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// The visual check the first stack pass asked for, kept at 4× so the geometry reads: 3
    /// tiers × the figures 0, 5, 41, 128 and 512 GB, on light, dark and mid-blue strips, written
    /// to `.build/stack-check/` as one PNG per cell per surface plus a contact sheet per
    /// appearance, and asserted pixel by pixel so
    /// "the 9 pt line is legible, the block fits, the figure never shifts its baseline, and the
    /// tint stops at the caption — and at the alert tier" is a fact rather than an impression.
    @Test("the stack contact sheet: caption legible, block fits, baseline steady, tint on the caption only")
    @MainActor
    func stackContactSheet() throws {
        let scale = 4
        let out = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/StorageWatchTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent(".build/stack-check", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        var written: [URL] = []
        for variant in Self.sheetVariants {
            for tier in Self.sheetTiers {
                // Where the figure's ink landed, per value: the same rows for every value is
                // the claim that the baseline never shifts.
                var figureEdges: [(first: Int, last: Int)] = []

                for free in Self.stackFrees {
                    let bounds = stackBounds(free: free)
                    let big = MenuBarGauge.stackBigBaseline(in: bounds)
                    let small = MenuBarGauge.stackSmallBaseline(in: bounds)
                    let figure = MenuBarGauge.stackFigure(free: free)

                    // A transparent plate: the ink's own coverage, so the geometry can be
                    // measured without a background answering for it.
                    let plate = try renderStack(free: free, tier: tier, background: nil, in: variant.appearance, scale: scale)

                    // Vertical fit: the top and bottom rows of the box are untouched, so
                    // neither line is clipped by it. Same question on the two sides.
                    #expect(stackRowInk(plate, row: 0) == 0,
                        "\(tier) at \(figure) GB is clipped at the top in \(variant.name)")
                    #expect(stackRowInk(plate, row: plate.pixelsHigh - 1) == 0,
                        "\(tier) at \(figure) GB is clipped at the bottom in \(variant.name)")
                    #expect(stackColumnInk(plate, col: 0) == 0,
                        "\(tier) at \(figure) GB is clipped at the left in \(variant.name)")
                    #expect(stackColumnInk(plate, col: plate.pixelsWide - 1) == 0,
                        "\(tier) at \(figure) GB is clipped at the right in \(variant.name)")

                    // Both lines drew, and each is where its baseline says it is. The two bands
                    // are split halfway across the designed gap, because a line of text always
                    // bleeds a pixel or two below its own baseline — asking them to part at the
                    // baseline itself would be asking the fringe to be nothing.
                    let split = big - MenuBarGauge.stackGap / 2
                    let bigRows = stackInkRows(plate, low: split, high: bounds.maxY, scale: scale)
                    let smallRows = stackInkRows(plate, low: 0, high: split, scale: scale)
                    #expect(!bigRows.isEmpty, "\(tier) at \(figure) GB has no figure in \(variant.name)")
                    #expect(!smallRows.isEmpty, "\(tier) at \(figure) GB has no caption in \(variant.name)")
                    // The 9 pt line is a real line, not a smudge: it has ink of its own, and
                    // the gap under the figure stays clean.
                    #expect(stackPainted(plate) > 500, "\(tier) at \(figure) GB is too thin in \(variant.name)")
                    #expect(smallRows.first! - bigRows.last! >= 2,
                        "\(tier) at \(figure) GB runs its two lines together in \(variant.name)")
                    figureEdges.append((bigRows.first!, bigRows.last!))

                    // The colour rule, on both surfaces: the menu bar and the mid-blue
                    // wallpaper. These are the PNGs the sheet keeps, so what a reviewer opens
                    // is what the status item draws.
                    for surface in [(key: "bar", value: variant.bar), (key: "blue", value: Self.wallpaperBlue)] {
                        let rep = try renderStack(
                            free: free, tier: tier, background: surface.value,
                            in: variant.appearance, scale: scale
                        )
                        let stem = surface.key == "bar"
                            ? "\(variant.name)-\(tier.label)-\(figure)"
                            : "\(variant.name)-blue-\(tier.label)-\(figure)"
                        let url = out.appendingPathComponent("\(stem).png")
                        try write(rep, to: url)
                        written.append(url)

                        // What each line lands as, composited on the plate it was drawn over.
                        let wantFigure = try #require(blended(
                            srgb(MenuBarGauge.stackNumberColor, in: variant.appearance) ?? .labelColor,
                            over: surface.value
                        ))
                        let wantCaption = try #require(blended(
                            srgb(MenuBarGauge.stackCaptionColor(for: tier), in: variant.appearance) ?? .secondaryLabelColor,
                            over: surface.value
                        ))
                        // The figure is drawn, in the menu bar's own label ink, at every tier
                        // and on every plate — that is what keeps it legible on a blue wallpaper.
                        #expect(stackBandInk(rep, want: wantFigure, low: big, high: bounds.maxY, scale: scale) > 60,
                            "\(tier) on \(surface.key) in \(variant.name): the figure must be label ink")
                        // The caption is drawn, in the ink the rule promises: plain secondary at
                        // the calm and amber tiers, the brighter vermilion at alert.
                        #expect(stackBandInk(rep, want: wantCaption, low: small, high: big, scale: scale) > 60,
                            "\(tier) on \(surface.key) in \(variant.name): the caption must be \(tier.label) ink")
                        if tier == .alert {
                            // The one tier that tints: the hue is on the caption and not one
                            // pixel of it above the figure's baseline.
                            let hue = try #require(srgb(MenuBarGauge.stackCaptionAlert, in: variant.appearance))
                            #expect(stackBandInk(rep, want: hue, low: big, high: bounds.maxY, scale: scale) == 0,
                                "alert on \(surface.key) in \(variant.name): the figure must never take the tier colour")
                            #expect(stackBandInk(rep, want: hue, low: small, high: big, scale: scale)
                                > stackBandInk(rep, want: hue, low: big, high: bounds.maxY, scale: scale),
                                "alert on \(surface.key) in \(variant.name): the caption carries the tier, not the figure")
                        } else {
                            // The two neutral tiers carry no hue at all: neither amber — which
                            // used to tint this line and no longer does — nor vermilion appears
                            // in the caption, on the bar or on a wallpaper.
                            for hot in [GaugeTier.busy, .alert] {
                                let hue = try #require(srgb(hot.arcColor, in: variant.appearance))
                                #expect(stackBandInk(rep, want: hue, low: small, high: big, scale: scale) == 0,
                                    "\(tier) on \(surface.key) in \(variant.name): the caption must stay secondary ink")
                            }
                        }
                    }
                }

                // The baseline never shifts: `0`, `5`, `41`, `128` and `512` put the figure's
                // ink on the same rows, within a pixel of anti-aliasing — which is only the
                // rounding the glyph shapes themselves differ by. That is the pixel proof of
                // what the layout promises one step further down.
                let reference = try #require(figureEdges.first)
                for (index, edge) in figureEdges.enumerated() {
                    #expect(abs(edge.first - reference.first) <= 1 && abs(edge.last - reference.last) <= 1,
                        "\(Self.stackFrees[index]) GB moved the figure: \(edge) against \(reference) at \(tier) in \(variant.name)")
                }
                // The promise itself: neither baseline takes the figure as an argument, so no
                // value can shift either line — the box's height is all they read.
                for free in Self.stackFrees {
                    #expect(MenuBarGauge.stackBigBaseline(in: stackBounds(free: free))
                        == MenuBarGauge.stackBigBaseline(in: stackBounds(free: Self.stackFrees[0])))
                    #expect(MenuBarGauge.stackSmallBaseline(in: stackBounds(free: free))
                        == MenuBarGauge.stackSmallBaseline(in: stackBounds(free: Self.stackFrees[0])))
                }
            }

            let sheet = try stackGrid(variant: variant)
            let url = out.appendingPathComponent("contact-\(variant.name).png")
            try write(sheet, to: url)
            written.append(url)
        }

        #expect(written.count == Self.sheetVariants.count
            * (Self.sheetTiers.count * Self.stackFrees.count * 2 + 1))
        for url in written {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = try #require(attributes[.size] as? Int)
            #expect(size > 0, "\(url.lastPathComponent) is empty")
        }
    }

    // MARK: - Stack v2
    //
    // The second pass on the stack is a legibility pass, and legibility is a question about
    // pixels at the size the menu bar actually gives a title — one pixel per point — so the
    // sheet below is drawn at the bar's real scale, like the compact sheet, and its colour
    // assertions are directional: at 1 px per pt a glyph stroke is a pixel wide and hardly any
    // pixel is pure ink. The 4× sheet above stays, because it is the right magnification for
    // asking where the two baselines landed.

    /// The free-space figures the stack v2 sheet prints: 0, 5, 41, 128, 512 GB.
    private static let stack2Frees: [Int64] = [0, 5, 41, 128, 512].map { Int64($0) * 1_000_000_000 }

    @Test("the stack v2 caption is bigger ink than the line it replaces, inside the width bound")
    @MainActor
    func stack2LegibilityBudget() {
        // The caption went from 7 pt to 9 pt: the same words, measurably more ink, and the
        // tracking was cut to pay for it. Both halves of that trade have to hold.
        let seven = NSFont.monospacedSystemFont(ofSize: 7, weight: .regular)
        #expect(MenuBarGauge.stackSmallFont.pointSize > seven.pointSize)
        #expect(MenuBarGauge.stackSmallFont.capHeight > seven.capHeight)
        #expect(MenuBarGauge.stackAdvance(
            MenuBarGauge.stackCaption,
            font: MenuBarGauge.stackSmallFont,
            tracking: MenuBarGauge.stackTracking
        ) > MenuBarGauge.stackAdvance(MenuBarGauge.stackCaption, font: seven, tracking: 0.8))
        // The figure grew a point too, and the pair still never asks for more bar than it is given.
        #expect(MenuBarGauge.stackBigFont.pointSize > 12)
        #expect(MenuBarGauge.stackHeight <= MenuBarGauge.stackBarThickness)
        // The width bound the pass set: the widest figure it can print — 512 GB — stays inside
        // ~46 pt, and every figure costs the same room, because the caption is the wider line at
        // all of them.
        for gigabytes in [0, 5, 41, 128, 512] {
            let free = Int64(gigabytes) * gb
            #expect(MenuBarGauge.stackWidth(free: free) <= 46, "\(gigabytes) GB is over the width bound")
        }
        #expect(MenuBarGauge.stackAdvance(
            MenuBarGauge.stackCaption,
            font: MenuBarGauge.stackSmallFont,
            tracking: MenuBarGauge.stackTracking
        ) > MenuBarGauge.stackAdvance("512", font: MenuBarGauge.stackBigFont))
        // Still the compact of the two drawn styles: the whole stack costs less room than the
        // bar glyph plus its digits.
        #expect(MenuBarGauge.stackTitleWidth(free: 512 * gb) < MenuBarGauge.barTitleWidth(free: 512 * gb))
    }

    /// Pixels in one horizontal band of a plate that are `ink` laid over `back`: the
    /// directional test `compactInk` makes, asked of one line of the stack at a time. The band
    /// is given in the box's own bottom-up points, so a line is addressed by its baseline, and
    /// the test is on directions rather than colour counts because at the bar's real scale a
    /// glyph stroke is one pixel wide and almost no pixel is pure.
    private func stack2Ink(
        _ rep: NSBitmapImageRep,
        ink: NSColor,
        over back: NSColor,
        low: CGFloat = -.infinity,
        high: CGFloat = .infinity,
        scale: Int,
        minAlpha: CGFloat = 0.85
    ) -> Int {
        guard let want = blended(ink, over: back),
              let w = want.usingColorSpace(.sRGB), let b = back.usingColorSpace(.sRGB) else { return 0 }
        let vr = w.redComponent - b.redComponent
        let vg = w.greenComponent - b.greenComponent
        let vb = w.blueComponent - b.blueComponent
        let vv = vr * vr + vg * vg + vb * vb
        guard vv > 0 else { return 0 }
        var count = 0
        for row in 0..<rep.pixelsHigh {
            let y = (CGFloat(rep.pixelsHigh - row) - 0.5) / CGFloat(scale)
            guard y > low, y <= high else { continue }
            for col in 0..<rep.pixelsWide {
                guard let pixel = rep.colorAt(x: col, y: row)?.usingColorSpace(.sRGB) else { continue }
                let dr = pixel.redComponent - b.redComponent
                let dg = pixel.greenComponent - b.greenComponent
                let db = pixel.blueComponent - b.blueComponent
                let dv = dr * vr + dg * vg + db * vb
                let dd = (dr * dr + dg * dg + db * db).squareRoot()
                guard dd > 3.0 / 255 else { continue }
                if dv / vv >= minAlpha, dv / (dd * vv.squareRoot()) >= 0.98 { count += 1 }
            }
        }
        return count
    }

    /// The rows of a plate that carry ink worth the name, counted from the top of the bitmap.
    /// A threshold rather than "any alpha at all", because at one pixel per point a glyph sheds
    /// a percent or two of fringe past its own bounds, and a row of fringe is not a clipped row.
    private func stack2InkRows(_ rep: NSBitmapImageRep, minAlpha: CGFloat = 0.05) -> [Int] {
        var rows: [Int] = []
        for row in 0..<rep.pixelsHigh {
            var inked = 0
            for col in 0..<rep.pixelsWide {
                if rep.colorAt(x: col, y: row)?.alphaComponent ?? 0 > minAlpha { inked += 1 }
            }
            if inked > 0 { rows.append(row) }
        }
        return rows
    }

    /// Pixels in one horizontal band that are not the plate's own background — how much room a
    /// line of the stack actually takes at the bar's scale, whichever ink it landed as. The band
    /// is in points and the plate is one pixel per point, which is the scale this sheet draws at.
    private func stack2BandDeviates(
        _ rep: NSBitmapImageRep,
        _ back: NSColor,
        low: CGFloat,
        high: CGFloat
    ) -> Int {
        guard let b = back.usingColorSpace(.sRGB) else { return 0 }
        var count = 0
        for row in 0..<rep.pixelsHigh {
            let y = CGFloat(rep.pixelsHigh - row) - 0.5
            guard y > low, y <= high else { continue }
            for col in 0..<rep.pixelsWide {
                guard let pixel = rep.colorAt(x: col, y: row)?.usingColorSpace(.sRGB) else { continue }
                if abs(pixel.redComponent - b.redComponent) > 3.0 / 255
                    || abs(pixel.greenComponent - b.greenComponent) > 3.0 / 255
                    || abs(pixel.blueComponent - b.blueComponent) > 3.0 / 255 { count += 1 }
            }
        }
        return count
    }

    /// The stack v2 sheet: 3 tiers × 5 figures on the menu bar's own strip and the same grid
    /// again on a mid-blue one, every title drawn at the size the status item draws it — one
    /// pixel per point, no upscaling, because "is the caption readable in a real menu bar" is
    /// only answered at that size.
    @MainActor
    private func stack2Grid(variant: SheetVariant) throws -> NSBitmapImageRep {
        let cell = NSSize(
            width: MenuBarGauge.stackWidth(free: 41 * gb),
            height: MenuBarGauge.stackHeight
        )
        let gap: CGFloat = 10
        let rowLabel: CGFloat = 76
        let heading: CGFloat = 18
        let valueRow: CGFloat = 20
        let pad: CGFloat = 14
        let stripPad: CGFloat = 8
        let cols = CGFloat(Self.stack2Frees.count)
        let rows = CGFloat(Self.sheetTiers.count)
        let gridHeight = rows * cell.height + (rows - 1) * gap
        let width = pad + rowLabel + cols * cell.width + (cols - 1) * gap + pad
        // One column of bands, top to bottom: the menu bar's heading, its grid, the figures it
        // printed, a gap, the blue strip's heading, and the same grid again inside the strip.
        let height = pad + heading + gridHeight + valueRow + gap + heading + 2 * stripPad + gridHeight + pad
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width), pixelsHigh: Int(height),
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        // One pixel per point: the sheet is the menu bar, not a poster of it.
        rep.size = NSSize(width: width, height: height)
        let appearance = try #require(NSAppearance(named: variant.appearance))
        let ink = srgb(Ledger.inkNS, in: variant.appearance) ?? .labelColor
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            variant.bar.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()

            /// Draws one heading plus its three tier rows, counting down from `top`, and hands
            /// back the floor of the last row. The context is not flipped, so every position is
            /// measured from the ceiling of the sheet.
            @MainActor func block(_ title: String, top: CGFloat, strip: NSColor?, labelInk: NSColor) -> CGFloat {
                drawLabel(title, at: NSPoint(x: pad, y: top - heading + 4), color: ink)
                if let strip {
                    strip.setFill()
                    NSBezierPath(roundedRect: NSRect(
                        x: pad,
                        y: top - heading - gridHeight - 2 * stripPad,
                        width: width - 2 * pad,
                        height: gridHeight + 2 * stripPad
                    ), xRadius: 4, yRadius: 4).fill()
                }
                var rowFloor = top - heading
                for (row, tier) in Self.sheetTiers.enumerated() {
                    rowFloor = top - heading - CGFloat(row) * (cell.height + gap) - cell.height
                    drawLabel(tierName(tier), at: NSPoint(x: pad + 2, y: rowFloor + cell.height / 2 - 6), color: labelInk)
                    for (col, free) in Self.stack2Frees.enumerated() {
                        let x = pad + rowLabel + CGFloat(col) * (cell.width + gap)
                        MenuBarGauge.stackImage(free: free, tier: tier)
                            .draw(in: NSRect(x: x, y: rowFloor, width: cell.width, height: cell.height))
                    }
                }
                return rowFloor
            }

            // The menu bar's own strip is the page: the same ink the status item would give the
            // title, at the same size, with nothing between the two.
            let lastRow = block("on the menu bar (real size: 1 px per pt)", top: height - pad, strip: nil, labelInk: ink)
            let labels = lastRow - valueRow + 4
            for (col, free) in Self.stack2Frees.enumerated() {
                let x = pad + rowLabel + CGFloat(col) * (cell.width + gap)
                drawLabel(MenuBarGauge.stackFigure(free: free), at: NSPoint(x: x, y: labels), color: ink, centeredIn: cell.width)
            }
            // The mid-blue strip: the wallpaper case, in the same columns. The figure is the
            // label colour composited onto the blue at every tier; only the caption moves hue,
            // and only at alert.
            _ = block(
                "on mid-blue (tinted at alert only)",
                top: labels - valueRow - gap,
                strip: Self.wallpaperBlue,
                labelInk: .white
            )
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// The visual check the second stack pass asked for: the figures 0, 5, 41, 128 and 512 GB
    /// across the three tiers, on light, dark and mid-blue strips at the menu bar's real scale,
    /// written to `.build/stack2-check/` as one PNG per cell per surface plus a contact sheet per
    /// appearance, and asserted pixel by pixel so "the 9 pt caption is legible at 1 px per point,
    /// the block fits the bar with nothing clipped, and the tint is amber-free and alert-only"
    /// is a fact rather than an impression.
    @Test("the stack v2 contact sheet: real scale, caption legible, nothing clipped, amber never")
    @MainActor
    func stack2ContactSheet() throws {
        // The menu bar's own scale. The first stack sheet is drawn at 4× to be inspected; this
        // one is not, because the thing being inspected is legibility at the size the bar gives.
        let scale = 1
        let out = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/StorageWatchTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent(".build/stack2-check", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        var written: [URL] = []
        for variant in Self.sheetVariants {
            let amber = try #require(srgb(MenuBarGauge.amberNS, in: variant.appearance))
            let alert = try #require(srgb(MenuBarGauge.stackCaptionAlert, in: variant.appearance))
            let secondary = try #require(srgb(MenuBarGauge.stackCaptionInk, in: variant.appearance))
            let label = try #require(srgb(NSColor.labelColor, in: variant.appearance))

            for tier in Self.sheetTiers {
                // Where the whole block landed, per value: the same rows for every value is the
                // claim that neither line shifts when the digit count does.
                var edges: [(first: Int, last: Int)] = []

                for free in Self.stack2Frees {
                    let bounds = stackBounds(free: free)
                    let big = MenuBarGauge.stackBigBaseline(in: bounds)
                    let split = big - MenuBarGauge.stackGap / 2
                    let figure = MenuBarGauge.stackFigure(free: free)

                    // A transparent plate at the bar's own scale: the ink's own coverage, so
                    // the vertical fit is measured without a background answering for it.
                    let plate = try renderStack(
                        free: free, tier: tier, background: nil, in: variant.appearance, scale: scale
                    )
                    #expect(plate.pixelsHigh == Int(MenuBarGauge.stackHeight)
                        * scale, "the plate is not the bar's own height in \(variant.name)")
                    let inked = stack2InkRows(plate)
                    let first = try #require(inked.first, "\(tier) at \(figure) GB drew nothing in \(variant.name)")
                    let last = try #require(inked.last, "\(tier) at \(figure) GB drew nothing in \(variant.name)")
                    // Nothing is clipped: the row along the ceiling of the box and the row along
                    // its floor are still bare, so the point of inset is doing its job at the
                    // scale the bar draws at, not only in the layout above it.
                    #expect(first > 0, "\(tier) at \(figure) GB touches the top of the bar in \(variant.name)")
                    #expect(last < plate.pixelsHigh - 1,
                        "\(tier) at \(figure) GB touches the bottom of the bar in \(variant.name)")
                    // The two lines stay two lines: at least one whole row between them carries
                    // no ink at all — the gap the box promises — and together they spend the
                    // height the pass gave them, which is what a 20 pt box never did.
                    let bare = (first...last).filter { !inked.contains($0) }
                    #expect(!bare.isEmpty,
                        "\(tier) at \(figure) GB runs its two lines together in \(variant.name)")
                    #expect(last - first + 1 >= 15,
                        "\(tier) at \(figure) GB does not use the bar's height in \(variant.name)")
                    #expect(stackPainted(plate) > 120, "\(tier) at \(figure) GB is too thin in \(variant.name)")
                    edges.append((first, last))

                    for surface in [(key: "bar", value: variant.bar), (key: "blue", value: Self.wallpaperBlue)] {
                        let rep = try renderStack(
                            free: free, tier: tier, background: surface.value,
                            in: variant.appearance, scale: scale
                        )
                        let stem = surface.key == "bar"
                            ? "\(variant.name)-\(tier.label)-\(figure)"
                            : "\(variant.name)-blue-\(tier.label)-\(figure)"
                        let url = out.appendingPathComponent("\(stem).png")
                        try write(rep, to: url)
                        written.append(url)

                        // The figure is the menu bar's own label ink at every tier, on the bar
                        // and composited on blue alike: the big line never takes the hue.
                        #expect(stack2Ink(rep, ink: label, over: surface.value, low: split, high: bounds.maxY, scale: scale) > 20,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name): the figure must be label ink")
                        // The caption is legible at the size the bar gives it: the line puts a
                        // real amount of ink on the plate — a whole 9 pt line, not a smudge —
                        // and the ink that lands is the ink the rule promises: plain secondary at
                        // the two neutral tiers, the brighter vermilion at alert.
                        #expect(stack2BandDeviates(rep, surface.value, low: -.infinity, high: split) > 90,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name): the caption is barely there")
                        let captionInk = tier == .alert ? alert : secondary
                        #expect(stack2Ink(
                            rep, ink: captionInk, over: surface.value,
                            low: -.infinity, high: split, scale: scale, minAlpha: 0.45
                        ) > 50, "\(tier) at \(figure) on \(surface.key) in \(variant.name): the caption must read as \(tier == .alert ? "vermilion" : "secondary") ink")
                        #expect(stack2Ink(rep, ink: captionInk, over: surface.value, low: -.infinity, high: split, scale: scale) > 10,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name): the caption has no solid ink")
                        // Not one pixel of amber, at any tier: the middle tier is a warning about
                        // the disk, not a colour on the caption.
                        #expect(stack2Ink(rep, ink: amber, over: surface.value, scale: scale, minAlpha: 0.5) == 0,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name) carries amber")
                        // Vermilion is the alert tier's alone, and it stops at the caption: the
                        // two neutral tiers have none of it anywhere, and the alert tier has none
                        // of it above the figure's baseline.
                        let alertInCaption = stack2Ink(
                            rep, ink: alert, over: surface.value, low: -.infinity, high: split, scale: scale, minAlpha: 0.5
                        )
                        let alertInFigure = stack2Ink(
                            rep, ink: alert, over: surface.value, low: split, high: bounds.maxY, scale: scale, minAlpha: 0.5
                        )
                        #expect(alertInFigure == 0,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name): the figure carries the alert hue")
                        if tier == .alert {
                            #expect(alertInCaption > 50,
                                "alert at \(figure) on \(surface.key) in \(variant.name): the caption must carry the hue")
                        } else {
                            #expect(alertInCaption == 0,
                                "\(tier) at \(figure) on \(surface.key) in \(variant.name): the caption must stay neutral")
                        }
                    }
                }

                // The block never shifts: every figure puts its ink on the same rows of the bar,
                // within a pixel of anti-aliasing — the pixel proof, at real scale, that both
                // baselines ignore the figure.
                let reference = try #require(edges.first)
                for (index, edge) in edges.enumerated() {
                    #expect(abs(edge.first - reference.first) <= 1 && abs(edge.last - reference.last) <= 1,
                        "\(Self.stack2Frees[index]) GB moved the block: \(edge) against \(reference) at \(tier) in \(variant.name)")
                }
            }

            let sheet = try stack2Grid(variant: variant)
            let url = out.appendingPathComponent("contact-\(variant.name).png")
            try write(sheet, to: url)
            written.append(url)
        }

        #expect(written.count == Self.sheetVariants.count
            * (Self.sheetTiers.count * Self.stack2Frees.count * 2 + 1))
        for url in written {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = try #require(attributes[.size] as? Int)
            #expect(size > 0, "\(url.lastPathComponent) is empty")
        }
    }

    @Test("the compact line is the default style, and every older style keeps its slot")
    @MainActor
    func compactIsTheDefaultStyle() {
        // No stored preference lands on the compact line; the five styles that shipped stay put.
        #expect(MenuBarStyle.default == .compact)
        #expect(AppSettings.default.menuBarStyle == .compact)
        #expect(MenuBarStyle.ordered.first == .compact)
        #expect(MenuBarStyle.ordered.contains(.stack))
        #expect(MenuBarStyle.ordered.contains(.bar))
        #expect(MenuBarStyle.ordered.count == 6)
        // Each style's own short key, so a stored choice survives the next default moving.
        #expect(MenuBarStyle.compact.rawValue == "compact")
        #expect(MenuBarStyle.compact.label == "Compact")
        #expect(MenuBarStyle.stack.rawValue == "stack")
        #expect(MenuBarStyle.stack.label == "Stack")
    }

    // MARK: - Compact
    //
    // The default style is one line of the menu bar's own text, so what has to be checked is
    // the size of that text, the ink it is allowed to take, and whether it can actually be read
    // in a real menu bar — which is a question about pixels at 1 px per point, not about a
    // drawing at 4×.

    /// The free-space figures the compact sheet prints: 0, 5, 41, 128, 512 GB.
    private static let compactFrees: [Int64] = [0, 5, 41, 128, 512].map { Int64($0) * 1_000_000_000 }

    /// The two states the compact line has: the bar's own ink, and vermilion.
    private static let compactStates: [(name: String, tier: GaugeTier)] = [
        ("neutral", .calm),
        ("vermilion", .alert),
    ]

    /// Air left around a title inside its strip, in points.
    private static let compactPad: CGFloat = 6

    @Test("the compact title is the bar's own integer figure, unit attached")
    func compactFigureReusesTheBarFormatting() {
        // The feature pass's example, and the same string the `Bar` style prints beside its
        // glyph: one formatting rule, so the two styles cannot disagree about a disk.
        #expect(MenuBarGauge.compactFigure(free: 41_500_000_000) == "41 GB")
        #expect(MenuBarGauge.compactFigure(free: 41_500_000_000) == MenuBarGauge.barFigure(free: 41_500_000_000))
        #expect(MenuBarGauge.compactFigure(free: 41_500_000_000) == ByteFormat.wholeString(41_500_000_000))
        // Floored, never rounded up: a meter about free space must not promise room it has not
        // got.
        #expect(MenuBarGauge.compactFigure(free: 41_999_999_999) == "41 GB")
        #expect(MenuBarGauge.compactFigure(free: 42_000_000_000) == "42 GB")
        // One line, no "free" word (the tooltip and the dropdown carry the direction), no
        // decimals, no percent.
        let text = MenuBarGauge.compactFigure(free: 41_500_000_000)
        #expect(!text.contains("."))
        #expect(!text.contains("%"))
        #expect(!text.lowercased().contains("free"))
        #expect(!text.contains("\n"))
        // The unit ladder is `ByteFormat`'s own, so the figures the rest of the app prints are
        // the figures this one prints, minus the decimals.
        #expect(MenuBarGauge.compactFigure(free: 5 * 1_000_000_000) == "5 GB")
        #expect(MenuBarGauge.compactFigure(free: 128 * 1_000_000_000) == "128 GB")
        #expect(MenuBarGauge.compactFigure(free: 512 * 1_000_000_000) == "512 GB")
        #expect(MenuBarGauge.compactFigure(free: 2_400_000_000_000) == "2 TB")
        #expect(MenuBarGauge.compactFigure(free: 0) == "0 B")
        #expect(MenuBarGauge.compactFigure(free: -1) == "0 B")
    }

    @Test("the compact text stays neutral at ink and amber and turns vermilion only at alert")
    @MainActor
    func compactTierInkRule() {
        // The ink tier and the amber tier get the same answer, and it is the menu bar's own label
        // colour —
        // the ink that is guaranteed to read on a light bar, a dark bar and a blue wallpaper.
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            #expect(srgb(MenuBarGauge.compactColor(for: .calm), in: name)
                == srgb(NSColor.labelColor, in: name))
            #expect(srgb(MenuBarGauge.compactColor(for: .busy), in: name)
                == srgb(NSColor.labelColor, in: name))
            #expect(srgb(MenuBarGauge.compactColor(for: .alert), in: name)
                == srgb(Ledger.accentNS, in: name))
            // Amber is not an answer this style can give at all: the middle tier is neutral too.
            #expect(srgb(MenuBarGauge.compactColor(for: .busy), in: name)
                != srgb(MenuBarGauge.amberNS, in: name))
            #expect(srgb(MenuBarGauge.compactColor(for: .busy), in: name)
                != srgb(GaugeTier.busy.arcColor, in: name))
        }
        // The rule is in the function's signature, not in a branch a caller can skip: the
        // neutral colour is the same token for ink and amber, and only alert differs.
        #expect(MenuBarGauge.compactColor(for: .calm) == MenuBarGauge.compactColor(for: .busy))
        #expect(MenuBarGauge.compactColor(for: .busy) != MenuBarGauge.compactColor(for: .alert))
        // Vermilion is the one hue, and it is the theme's own — the same token the glyphs use at
        // the alert tier.
        #expect(MenuBarGauge.compactColor(for: .alert) == GaugeTier.alert.arcColor)
    }

    @Test("the compact title is one line at the menu bar's own text size")
    @MainActor
    func compactTitleIsMenuBarText() throws {
        let free: Int64 = 41_500_000_000
        let title = MenuBarGauge.compactTitle(free: free, tier: .calm)
        #expect(title.string == "41 GB")
        // The bar's own size, not a size below it: this is the whole legibility argument.
        let font = try #require(title.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == NSFont.menuBarFont(ofSize: 0).pointSize)
        #expect(font == MenuBarGauge.compactFont)
        #expect(MenuBarGauge.compactFont == MenuBarGauge.menuFont)
        // Monospaced, so the digits keep their column between polls.
        #expect(MenuBarGauge.compactFont.fontDescriptor.symbolicTraits.contains(.monoSpace))
        // The ink is the tier's answer, carried on the string the button draws.
        #expect(title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            == MenuBarGauge.compactColor(for: .calm))
        #expect(MenuBarGauge.compactTitle(free: free, tier: .alert).attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            == MenuBarGauge.compactColor(for: .alert))
        // One line, vertically inside the bar the system gives it.
        #expect(title.size().height < MenuBarGauge.stackBarThickness)
        // The width the feature pass asked for: ~40–45 pt for the example figure, and the whole
        // title is that text — there is no glyph beside it to pay for.
        let width = MenuBarGauge.compactWidth(free: free)
        #expect(width >= 40)
        #expect(width <= 45)
        #expect(width == title.size().width)
        // Narrower than the bar style it replaces, and within a few points of the stack — the
        // two text styles cost the same room, and neither of them costs a second line.
        #expect(width < MenuBarGauge.barTitleWidth(free: free))
        #expect(width < MenuBarGauge.stackTitleWidth(free: free) + 6)
        #expect(MenuBarGauge.compactWidth(free: 512 * 1_000_000_000) < MenuBarGauge.stackBarThickness * 3)
    }

    @Test("the compact redraw gate moves with the figure it prints")
    func compactSignature() {
        let base = MenuBarGauge.signature(style: .compact, tier: .calm, percent: 9, freeText: "41 GB")
        #expect(base == MenuBarGauge.signature(style: .compact, tier: .calm, percent: 9, freeText: "41 GB"))
        // A gigabyte of drift changes what the title says, so it has to move the item.
        #expect(base != MenuBarGauge.signature(style: .compact, tier: .calm, percent: 9, freeText: "40 GB"))
        // The tier is part of the gate whatever the style, because at alert the text itself
        // changes colour.
        #expect(base != MenuBarGauge.signature(style: .compact, tier: .busy, percent: 9, freeText: "41 GB"))
        #expect(base != MenuBarGauge.signature(style: .compact, tier: .alert, percent: 9, freeText: "41 GB"))
        #expect(base != MenuBarGauge.signature(style: .compact, tier: .calm, percent: 10, freeText: "41 GB"))
        // Every style that prints a figure prints a different string, so switching style is
        // always a redraw.
        for other in [MenuBarStyle.stack, .bar, .disk, .text, .percent] {
            #expect(base != MenuBarGauge.signature(style: other, tier: .calm, percent: 9, freeText: "41 GB"))
        }
        // The gate is fed the figure the title prints, so sub-gigabyte noise stays invisible.
        let free: Int64 = 41_500_000_000
        #expect(MenuBarGauge.compactFigure(free: free)
            == MenuBarGauge.compactFigure(free: free + 400_000_000))
        #expect(MenuBarGauge.compactFigure(free: free)
            != MenuBarGauge.compactFigure(free: free + 900_000_000))
    }

    // MARK: - Compact rendering helpers

    /// Paints the compact title offscreen inside `appearanceName`, over an opaque `background`,
    /// at `scale` pixels per point, on a plate exactly the menu bar's own thickness tall — so
    /// what a test measures is what the status item draws, at the size it draws it.
    @MainActor
    private func renderCompact(
        free: Int64,
        tier: GaugeTier,
        background: NSColor,
        in appearanceName: NSAppearance.Name,
        scale: Int
    ) throws -> NSBitmapImageRep {
        let title = MenuBarGauge.compactTitle(free: free, tier: tier)
        let textSize = title.size()
        let wide = ceil(textSize.width) + Self.compactPad * 2
        let high = MenuBarGauge.stackBarThickness
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(wide) * scale, pixelsHigh: Int(high) * scale,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        // One pixel per point: the sheet is the menu bar, not a poster of it.
        rep.size = NSSize(width: wide, height: high)
        let appearance = try #require(NSAppearance(named: appearanceName))
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            background.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: wide, height: high)).fill()
            // The status item centres its title in the bar's thickness, so the plate does too.
            title.draw(at: NSPoint(x: Self.compactPad, y: (high - textSize.height) / 2))
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// Pixels of a rendered plate that are `ink` laid over `back`: a pixel counts when its
    /// deviation from the background runs along the ink's own direction — so an antialiased edge
    /// still belongs to that ink — and carries at least `minAlpha` of it. The test is on
    /// directions, not on colour counts, so it works at the menu bar's real 1 px per point, where
    /// a glyph stroke is a pixel wide and hardly any pixel is pure.
    private func compactInk(
        _ rep: NSBitmapImageRep,
        ink: NSColor,
        over back: NSColor,
        minAlpha: CGFloat = 0.85
    ) -> Int {
        guard let want = blended(ink, over: back),
              let w = want.usingColorSpace(.sRGB), let b = back.usingColorSpace(.sRGB) else { return 0 }
        let vr = w.redComponent - b.redComponent
        let vg = w.greenComponent - b.greenComponent
        let vb = w.blueComponent - b.blueComponent
        let vv = vr * vr + vg * vg + vb * vb
        guard vv > 0 else { return 0 }
        var count = 0
        for row in 0..<rep.pixelsHigh {
            for col in 0..<rep.pixelsWide {
                guard let pixel = rep.colorAt(x: col, y: row)?.usingColorSpace(.sRGB) else { continue }
                let dr = pixel.redComponent - b.redComponent
                let dg = pixel.greenComponent - b.greenComponent
                let db = pixel.blueComponent - b.blueComponent
                let dv = dr * vr + dg * vg + db * vb
                let dd = (dr * dr + dg * dg + db * db).squareRoot()
                guard dd > 3.0 / 255 else { continue }
                // Parallel to the ink's own direction, and at least `minAlpha` of the way along it.
                if dv / vv >= minAlpha, dv / (dd * vv.squareRoot()) >= 0.98 { count += 1 }
            }
        }
        return count
    }

    /// Pixels on one row of a plate that are not the plate's own background — the row along the
    /// top and the bottom of the bar is how "the title is clipped by the bar" is measured.
    private func compactRowDeviates(_ rep: NSBitmapImageRep, _ back: NSColor, row: Int) -> Int {
        guard row >= 0, row < rep.pixelsHigh, let b = back.usingColorSpace(.sRGB) else { return 0 }
        var count = 0
        for col in 0..<rep.pixelsWide {
            guard let pixel = rep.colorAt(x: col, y: row)?.usingColorSpace(.sRGB) else { continue }
            if abs(pixel.redComponent - b.redComponent) > 3.0 / 255
                || abs(pixel.greenComponent - b.greenComponent) > 3.0 / 255
                || abs(pixel.blueComponent - b.blueComponent) > 3.0 / 255 { count += 1 }
        }
        return count
    }

    /// True when two plates are the same picture, channel by channel, within one unit of 8-bit
    /// rounding. This is how "amber does not tint the text" is proven: the ink tier and the amber
    /// tier have to render the same pixels, because the style has no amber at all.
    private func compactRepsEqual(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Bool {
        guard lhs.pixelsWide == rhs.pixelsWide, lhs.pixelsHigh == rhs.pixelsHigh else { return false }
        for row in 0..<lhs.pixelsHigh {
            for col in 0..<lhs.pixelsWide {
                guard let a = lhs.colorAt(x: col, y: row)?.usingColorSpace(.sRGB),
                      let b = rhs.colorAt(x: col, y: row)?.usingColorSpace(.sRGB) else { return false }
                if abs(a.redComponent - b.redComponent) > 1.0 / 255
                    || abs(a.greenComponent - b.greenComponent) > 1.0 / 255
                    || abs(a.blueComponent - b.blueComponent) > 1.0 / 255 { return false }
            }
        }
        return true
    }

    /// The compact sheet: the two states across the five figures, once on the menu bar's own
    /// strip and once on a mid-blue one, every title drawn at the size the status item draws it
    /// — one pixel per point, no upscaling, because "can it be read in a real menu bar" is only
    /// answered at that size.
    @MainActor
    private func compactGrid(variant: SheetVariant) throws -> NSBitmapImageRep {
        let bar = MenuBarGauge.stackBarThickness          // 22 pt — the real menu bar
        let gap: CGFloat = 14
        let rowGap: CGFloat = 4
        let rowLabel: CGFloat = 92
        let heading: CGFloat = 20
        let pad: CGFloat = 16
        let stripPad: CGFloat = 8
        let cells = Self.compactFrees.map { ceil(MenuBarGauge.compactWidth(free: $0)) + Self.compactPad * 2 }
        let gridWidth = cells.reduce(0, +) + gap * CGFloat(cells.count - 1)
        let blockHeight = CGFloat(Self.compactStates.count) * bar
            + (CGFloat(Self.compactStates.count) - 1) * rowGap
        let width = pad + rowLabel + gridWidth + 2 * stripPad + pad
        // Two blocks: the bar's own, then the blue strip's, each under a heading.
        let height = pad + heading + blockHeight + rowGap + heading + 2 * stripPad + blockHeight + pad
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width), pixelsHigh: Int(height),
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = NSSize(width: width, height: height)
        let appearance = try #require(NSAppearance(named: variant.appearance))
        let ink = srgb(Ledger.inkNS, in: variant.appearance) ?? .labelColor
        appearance.performAsCurrentDrawingAppearance {
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            variant.bar.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()

            /// Draws one heading plus its two state rows, from `top` downwards, and hands back
            /// the ceiling of whatever is left. The context is not flipped, so every position is
            /// counted from the floor of the sheet.
            @MainActor func block(_ title: String, surface: NSColor, inset: CGFloat, top: CGFloat) -> CGFloat {
                drawLabel(title, at: NSPoint(x: pad, y: top - heading + 5), color: ink)
                var y = top - heading
                if inset > 0 {
                    surface.setFill()
                    NSBezierPath(roundedRect: NSRect(
                        x: pad + rowLabel - inset,
                        y: y - blockHeight - inset,
                        width: gridWidth + 2 * inset,
                        height: blockHeight + 2 * inset
                    ), xRadius: 4, yRadius: 4).fill()
                }
                for (row, state) in Self.compactStates.enumerated() {
                    let floor = y - CGFloat(row) * (bar + rowGap) - bar
                    drawLabel(state.name, at: NSPoint(x: pad + 4, y: floor + bar / 2 - 7), color: ink)
                    var x = pad + rowLabel + inset
                    for (col, free) in Self.compactFrees.enumerated() {
                        let string = MenuBarGauge.compactTitle(free: free, tier: state.tier)
                        string.draw(at: NSPoint(
                            x: x + Self.compactPad,
                            y: floor + (bar - string.size().height) / 2
                        ))
                        x += cells[col] + gap
                    }
                }
                return y - blockHeight - 2 * inset
            }

            // The menu bar's own strip is the page: the same ink the status item would give the
            // title, at the same size, with nothing between the two.
            let rest = block("on the menu bar (real size: 1 px per pt)", surface: variant.bar, inset: 0, top: height - pad)
            _ = block("on mid-blue (real size: 1 px per pt)", surface: Self.wallpaperBlue, inset: stripPad, top: rest - rowGap)
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// The visual check the feature pass asked for: the figures 0, 5, 41, 128 and 512 GB in the
    /// two states the style has — neutral ink and vermilion — composited on light, dark and
    /// mid-blue strips at the menu bar's real scale, written to `.build/compact-check/` as one
    /// PNG per cell per surface plus a sheet per appearance, and asserted pixel by pixel so
    /// "it reads at 1 px per point, the text is neutral until the alert tier, and amber never
    /// touches it" is a fact rather than an impression.
    @Test("the compact contact sheet: real menu-bar scale, neutral until alert, amber never")
    @MainActor
    func compactContactSheet() throws {
        // The menu bar's own scale. Every other sheet in this file is drawn at 4× to be
        // inspected; this one is not, because the thing being inspected is legibility at the
        // size the bar actually gives a title.
        let scale = 1
        let out = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/StorageWatchTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent(".build/compact-check", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        var written: [URL] = []
        for variant in Self.sheetVariants {
            let amber = try #require(srgb(MenuBarGauge.amberNS, in: variant.appearance))
            let vermilion = try #require(srgb(Ledger.accentNS, in: variant.appearance))
            let label = try #require(srgb(NSColor.labelColor, in: variant.appearance))

            for free in Self.compactFrees {
                // The amber rule, on the pixels: the middle tier draws exactly the picture the
                // ink tier draws, on the bar and on a blue wallpaper alike. There is no branch in
                // the style that could tint it, and this is the proof.
                let calmPlate = try renderCompact(
                    free: free, tier: .calm, background: variant.bar,
                    in: variant.appearance, scale: scale
                )
                let busyPlate = try renderCompact(
                    free: free, tier: .busy, background: variant.bar,
                    in: variant.appearance, scale: scale
                )
                #expect(compactRepsEqual(calmPlate, busyPlate),
                    "\(free) GB: the amber tier tints the compact text in \(variant.name)")

                for tier in Self.sheetTiers {
                    for surface in [(key: "bar", value: variant.bar), (key: "blue", value: Self.wallpaperBlue)] {
                        let rep = try renderCompact(
                            free: free, tier: tier, background: surface.value,
                            in: variant.appearance, scale: scale
                        )
                        let figure = MenuBarGauge.compactFigure(free: free)
                            .replacingOccurrences(of: " ", with: "")
                        // Named for the two states the style has, which is how the sheet labels
                        // them: the amber tier draws the neutral picture, so it gets no cell of
                        // its own — it is checked against the ink tier instead.
                        let state = tier == .alert ? "vermilion" : "neutral"
                        let stem = "\(variant.name)-\(surface.key)-\(state)-\(figure)"

                        // The whole title fits the bar's thickness: the rows along its ceiling and
                        // its floor are still the plate's own colour, so nothing is clipped.
                        #expect(compactRowDeviates(rep, surface.value, row: 0) == 0,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name) is clipped at the top")
                        #expect(compactRowDeviates(rep, surface.value, row: rep.pixelsHigh - 1) == 0,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name) is clipped at the bottom")

                        // Real ink landed, and it is the ink the rule promises: the menu bar's own
                        // label colour at the two neutral tiers, vermilion at the alert one — on
                        // the bar and composited on blue alike.
                        let want = try #require(srgb(MenuBarGauge.compactColor(for: tier), in: variant.appearance))
                        #expect(compactInk(rep, ink: want, over: surface.value) > 30,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name) did not draw \(figure)")
                        // Not one pixel of amber, at any tier: the middle tier is a warning about
                        // the disk, not a colour on the text.
                        #expect(compactInk(rep, ink: amber, over: surface.value, minAlpha: 0.5) == 0,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name) carries amber")
                        // The two hues are mutually exclusive, so the neutral tiers are not
                        // secretly vermilion and the alert tier is not secretly the label ink.
                        let other = tier == .alert ? label : vermilion
                        #expect(compactInk(rep, ink: other, over: surface.value, minAlpha: 0.5) == 0,
                            "\(tier) at \(figure) on \(surface.key) in \(variant.name) carries the wrong hue")

                        // The sheet's own cells: only the two states the style can show.
                        if tier != .busy {
                            let url = out.appendingPathComponent("\(stem).png")
                            try write(rep, to: url)
                            written.append(url)
                        }
                    }
                }
            }

            let sheet = try compactGrid(variant: variant)
            let url = out.appendingPathComponent("contact-\(variant.name).png")
            try write(sheet, to: url)
            written.append(url)
        }

        #expect(written.count == Self.sheetVariants.count
            * (Self.compactStates.count * Self.compactFrees.count * 2 + 1))
        for url in written {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = try #require(attributes[.size] as? Int)
            #expect(size > 0, "\(url.lastPathComponent) is empty")
        }
    }
}
