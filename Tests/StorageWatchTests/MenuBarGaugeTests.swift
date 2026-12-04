import AppKit
import Foundation
import Testing
@testable import StorageWatch

/// The menu-bar ring gauge: the pressure tier, the arc mapping, the strings that carry the
/// exact numbers, the drawn glyph and the settings key that picks the style.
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

    @Test("the arc maps 0% to nothing and 100% to a full ring, monotonically")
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
        let base = MenuBarGauge.signature(style: .ring, tier: .calm, percent: 91)
        // A fifth of a point of usage does not change what the glyph looks like.
        #expect(base == MenuBarGauge.signature(style: .ring, tier: .calm, percent: 91))
        #expect(base != MenuBarGauge.signature(style: .ring, tier: .calm, percent: 92))
        #expect(base != MenuBarGauge.signature(style: .ring, tier: .busy, percent: 91))
        #expect(base != MenuBarGauge.signature(style: .percent, tier: .calm, percent: 91))
        #expect(base != MenuBarGauge.signature(style: .text, tier: .calm, percent: 91))
    }

    // MARK: - The glyph

        /// Paints the glyph offscreen inside `appearanceName`, counting the pixels it covers
    /// and the pixels that carry the tier's own colour — so a draw that silently flattened
    /// to the label colour would fail here, not on a menu bar.
    @MainActor
    private func inspect(fraction: Double, tier: GaugeTier, in appearanceName: NSAppearance.Name) throws -> (painted: Int, arc: Int) {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        // 32 px for a 16 pt image: the @2x the menu bar asks for.
        rep.size = NSSize(width: 16, height: 16)
        guard let appearance = NSAppearance(named: appearanceName) else { return (-1, -1) }
        let glyph = MenuBarGauge.image(fraction: fraction, tier: tier)
        var painted = -1
        var arc = -1
        appearance.performAsCurrentDrawingAppearance {
            // The tier colour, as this appearance resolves it.
            guard let want = tier.arcColor.usingColorSpace(.sRGB) else { return }
            var wr = CGFloat(0), wg = CGFloat(0), wb = CGFloat(0), wa = CGFloat(0)
            want.getRed(&wr, green: &wg, blue: &wb, alpha: &wa)
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            glyph.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
            NSGraphicsContext.restoreGraphicsState()
            var covered = 0
            var matching = 0
            let tolerance: CGFloat = 8 / 255
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    guard let pixel = rep.colorAt(x: x, y: y) else { continue }
                    if pixel.alphaComponent > 0 { covered += 1 }
                    guard pixel.alphaComponent > 0.9, let srgb = pixel.usingColorSpace(.sRGB) else { continue }
                    var r = CGFloat(0), g = CGFloat(0), b = CGFloat(0), a = CGFloat(0)
                    srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
                    if abs(r - wr) <= tolerance, abs(g - wg) <= tolerance, abs(b - wb) <= tolerance {
                        matching += 1
                    }
                }
            }
            painted = covered
            arc = matching
        }
        return (painted, arc)
    }

    @Test("the ring is a 16pt non-template glyph that paints its tier colour in both appearances", arguments: [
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
            // The arc is three quarters of a 2 pt ring: dozens of pixels, all in the tier's
            // own colour.
            #expect(seen.arc > 60, "\(tier) must paint \(tier.arcColor) in \(name.rawValue)")
        }
    }

    @Test("an empty disk draws the track only, a full one the whole ring")
    @MainActor
    func glyphFill() throws {
        let empty = try inspect(fraction: 0, tier: .calm, in: .aqua)
        let full = try inspect(fraction: 1, tier: .alert, in: .aqua)
        // The hairline ring is always there; at 0 % nothing is stroked over it.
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
        #expect(store.settings.menuBarStyle == .ring)
        store.update { settings in settings.menuBarStyle = .percent }
        #expect(SettingsStore(defaults: suite).settings.menuBarStyle == .percent)
        store.update { settings in settings.menuBarStyle = .text }
        let reloaded = SettingsStore(defaults: suite)
        #expect(reloaded.settings.menuBarStyle == .text)
        // Writing the new key does not disturb its neighbours.
        #expect(reloaded.settings.alertThresholdBytes == AppSettings.default.alertThresholdBytes)
    }

    @Test("the style key is short, stable and defaults to the ring")
    func styleKey() throws {
        #expect(MenuBarStyle.default == .ring)
        #expect(MenuBarStyle.ring.rawValue == "ring")
        #expect(MenuBarStyle.text.rawValue == "text")
        #expect(MenuBarStyle.percent.rawValue == "percent")
        #expect(MenuBarStyle.ordered == [.ring, .text, .percent])
        #expect(MenuBarStyle.allCases.count == 3)
        #expect(MenuBarStyle.ring.label == "Ring")
        #expect(MenuBarStyle.text.label == "Text")
        #expect(MenuBarStyle.percent.label == "Percent")

        // A settings blob from before the gauge existed has no key at all: the default
        // survives, and so does everything else in the file.
        let older = """
        {"alertThresholdBytes":5000000000,"staleDays":3,"pollIntervalSeconds":90,\
        "preferTrashOverCommands":true,"includeGenericCacheBreakdown":false,\
        "genericCacheLimit":15,"sampleInterval":"6h","scanRoots":["~/projects"]}
        """
        let decoded = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: Data(older.utf8))
        #expect(decoded.menuBarStyle == .ring)
        #expect(decoded.alertThresholdBytes == 5_000_000_000)
        #expect(decoded.staleDays == 3)
        #expect(decoded.pollIntervalSeconds == 90)
        #expect(decoded.sampleInterval == .sixHours)
        // A value written by a future build decodes back to the default rather than
        // discarding the file.
        let unknown = #"{"menuBarStyle":"dial","alertThresholdBytes":7000000000}"#
        let forward = try JSONDecoder.settingsDecoding.decode(AppSettings.self, from: Data(unknown.utf8))
        #expect(forward.menuBarStyle == .ring)
        #expect(forward.alertThresholdBytes == 7_000_000_000)
    }
}
