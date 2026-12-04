import AppKit
import SwiftUI

// MARK: - Terminal Ledger
//
// Design tokens and shared components for the "Terminal Ledger" theme (see DESIGN.md):
// an accounting ledger printed on warm paper. Information-dense, zero chrome,
// monospaced numerals, hairline rules and exactly one accent colour.
//
// Controls stay native (buttons, checkboxes, menus, sliders) — they are restyled
// through tint and font only.

extension NSColor {
    /// sRGB colour from a `0xRRGGBB` literal.
    convenience init(ledgerHex hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    /// Colour that follows the effective appearance, so the ledger respects
    /// `prefers-color-scheme` without the views having to ask.
    /// `alpha` is applied inside the resolver, so a translucent token stays dynamic
    /// (`withAlphaComponent` on a catalog colour does not).
    static func ledgerDynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(ledgerHex: isDark ? dark : light).withAlphaComponent(alpha)
        }
    }
}

enum Ledger {
    // MARK: Palette
    //
    // Paper #F5F0E6 / ink #201A14 in light mode; warm charcoal paper #1E1B17 with
    // off-white ink #EDE6D8 in dark mode. Accent is ledger vermilion #B3401F, used
    // only for reclaim/delete actions, over-threshold warnings and the SAFE stamp.
    // In dark mode the same hue is lifted one step (#D9663F) so vermilion-on-paper
    // keeps WCAG AA contrast; solid fills stay at #B3401F so white labels stay legible.

    static let paperNS = NSColor.ledgerDynamic(light: 0xF5F0E6, dark: 0x1E1B17)
    static let paper = Color(nsColor: paperNS)
    static let inkNS = NSColor.ledgerDynamic(light: 0x201A14, dark: 0xEDE6D8)
    static let ink = Color(nsColor: inkNS)

    /// Secondary text. DESIGN.md specifies ink at 55%, which measures ~3.7:1 on the
    /// light paper and fails WCAG AA for small text; lifted to 65% (~5.1:1) to satisfy
    /// the theme's own AA hard rule. Hairlines stay at ink 15%.
    static let inkSecondary = Color(nsColor: inkNS).opacity(0.65)
    /// Tertiary text (annotations): ink at 55% — weight/opacity instead of a second hue.
    static let inkTertiary = Color(nsColor: inkNS).opacity(0.55)
    /// Rules: 1px hairlines at ink 15%.
    static let rule = Color(nsColor: inkNS).opacity(0.15)
    /// Dot leaders: a touch stronger than a hairline, still quiet.
    static let leader = Color(nsColor: inkNS).opacity(0.32)

    /// AppKit half of the accent, for the drawn menu-bar glyph and attributed titles.
    static let accentNS = NSColor.ledgerDynamic(light: 0xB3401F, dark: 0xD9663F)
    static let accent = Color(nsColor: accentNS)
    static let accentSolid = Color(nsColor: NSColor(ledgerHex: 0xB3401F))
    static let onAccent = Color.white

    // MARK: Type
    //
    // Monospaced for every numeral, path, size and date; proportional only for
    // prose labels and buttons. Tabular figures throughout.

    static func mono(_ style: Font.TextStyle = .body, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced).weight(weight)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, design: .monospaced).weight(weight)
    }

    static func prose(_ style: Font.TextStyle = .body, weight: Font.Weight = .regular) -> Font {
        .system(style).weight(weight)
    }

    /// Small-caps letterspaced heading, the way a ledger page names a column block.
    static func caption(_ size: CGFloat = 10) -> Font {
        .system(size: size, weight: .medium, design: .monospaced)
    }

    // MARK: Columns
    //
    // Fixed-width right-aligned columns keep every row in the ledger on the same grid.

    static let sizeColumnWidth = 8
    static let ageColumnWidth = 4
    static let measuring = pad("···")
    static let blank = pad("—")

    /// "  8.2 GB" — the size column, right-aligned in 8 monospaced characters.
    static func pad(_ text: String, width: Int = sizeColumnWidth) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }

    /// Right-aligned size column for a byte count.
    static func size(_ bytes: Int64) -> String {
        pad(ByteFormat.string(bytes))
    }

    /// Age column, e.g. "41d". Missing dates print an em dash.
    static func age(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return pad("—", width: ageColumnWidth) }
        return age(days: now.timeIntervalSince(date) / 86_400)
    }

    /// Age column from a day count, e.g. "41d" or "1.2y".
    static func age(days: Double) -> String {
        guard days.isFinite, days >= 0 else { return pad("—", width: ageColumnWidth) }
        if days >= 365 { return pad(String(format: "%.1fy", days / 365), width: ageColumnWidth) }
        return pad("\(Int(days.rounded()))d", width: ageColumnWidth)
    }

    /// Splits "33.4 GB" into the numeral and the unit, for the one big moment.
    static func split(_ bytes: Int64) -> (numeral: String, unit: String) {
        let text = ByteFormat.string(bytes)
        guard let space = text.firstIndex(of: " ") else { return (text, "") }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }

    // MARK: Dates
    //
    // ISO-style stamps so the printed date never depends on locale.

    static func dayStamp(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func timeStamp(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

/// The receipt printed at the foot of the Clean page after a quick clean.
struct LedgerReceipt: Sendable {
    let bytes: Int64
    let entries: Int
    let at: Date
    /// Set when a run was cancelled: the receipt prints what was actually reclaimed and
    /// says how many entries were skipped.
    var skipped: Int = 0
}

/// Delight #2: the receipt line. `RECLAIMED 33.4 GB · 6 ENTRIES · 12:04`, monospace,
/// ink at 65%, printed at the foot of the page it belongs to.
struct LedgerReceiptLine: View {
    let receipt: LedgerReceipt

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("RECLAIMED \(ByteFormat.string(receipt.bytes)) · \(receipt.entries) ENTRIES · \(Ledger.timeStamp(receipt.at))")
                .font(Ledger.mono(11))
                .tracking(1.2)
                .foregroundStyle(Ledger.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if receipt.skipped > 0 {
                Text("cancelled — \(receipt.skipped) entries skipped")
                    .font(Ledger.mono(10))
                    .foregroundStyle(Ledger.inkTertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Hairlines and section rules

/// 1px rule at ink 15%.
struct Hairline: View {
    var color: Color = Ledger.rule

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// Small-caps section rule: a letterspaced label followed by a hairline,
/// the way a ledger prints a block heading.
struct SectionRule: View {
    let title: String
    var trailing: String?

    init(_ title: String, trailing: String? = nil) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title.uppercased())
                .font(Ledger.caption())
                .tracking(1.6)
                .foregroundStyle(Ledger.inkSecondary)
            if let trailing {
                Text(trailing)
                    .font(Ledger.mono(10))
                    .foregroundStyle(Ledger.inkTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Hairline()
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Dot leader

/// Fills the gap between an entry name and its figures with "·" glyphs, exactly as
/// many as fit: no clipping at any window width, and it disappears before the name
/// is squeezed.
struct DotLeader: View {
    var pointSize: CGFloat = 11
    var color: Color = Ledger.leader

    /// Advance width of one "·" in the system monospaced face, measured once at 10pt.
    private static let advanceAt10: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        return ("·" as NSString).size(withAttributes: [.font: font]).width
    }()

    private static func advance(pointSize: CGFloat) -> CGFloat {
        max(1, advanceAt10 * pointSize / 10)
    }

    var body: some View {
        GeometryReader { proxy in
            let count = Int(proxy.size.width / Self.advance(pointSize: pointSize))
            if count > 0 {
                Text(String(repeating: "·", count: count))
                    .font(Ledger.mono(pointSize))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
        .layoutPriority(-1)
    }
}

// MARK: - The ledger row

/// One line of the ledger: `NAME ······ SIZE  AGE  [action]`.
/// Right-hand columns are fixed width so every row lands on the same grid.
struct LedgerLine<Trailing: View>: View {
    var name: String
    var nameFont: Font = Ledger.prose()
    var nameColor: Color = Ledger.ink
    /// Small-caps stamp printed beside the name ("safe", "review", a branch name).
    var badge: String? = nil
    var badgeColor: Color = Ledger.inkSecondary
    var size: String
    var sizeColor: Color = Ledger.ink
    var age: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(name)
                .font(nameFont)
                .foregroundStyle(nameColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)

            if let badge {
                Text(badge.uppercased())
                    .font(Ledger.caption())
                    .tracking(1.2)
                    .foregroundStyle(badgeColor)
                    .fixedSize()
                    .layoutPriority(1)
            }

            DotLeader()
                .frame(maxWidth: .infinity)

            Text(size)
                .font(Ledger.mono(.body))
                .foregroundStyle(sizeColor)
                .fixedSize()
                .layoutPriority(2)

            if let age {
                Text(age)
                    .font(Ledger.mono(11))
                    .foregroundStyle(Ledger.inkSecondary)
                    .fixedSize()
                    .layoutPriority(2)
            }

            trailing()
                .layoutPriority(2)
        }
    }
}

extension LedgerLine where Trailing == EmptyView {
    init(
        name: String,
        nameFont: Font = Ledger.prose(),
        nameColor: Color = Ledger.ink,
        badge: String? = nil,
        badgeColor: Color = Ledger.inkSecondary,
        size: String,
        sizeColor: Color = Ledger.ink,
        age: String? = nil
    ) {
        self.init(name: name, nameFont: nameFont, nameColor: nameColor, badge: badge, badgeColor: badgeColor, size: size, sizeColor: sizeColor, age: age, trailing: { EmptyView() })
    }
}

/// A ledger row with its hairline separator: the line plus optional sub-lines for
/// path and note, an optional proportion rule under the baseline, at a generous
/// height for legibility.
struct LedgerRow<Content: View>: View {
    var secondary: String?
    var note: String?
    var indent: CGFloat = 0
    /// When set, a 2px ink rule under the baseline filled by this fraction.
    var proportion: Double?
    var proportionColor: Color = Ledger.ink
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            content()
                .frame(minHeight: 22)
            if let secondary {
                Text(secondary)
                    .font(Ledger.mono(11))
                    .foregroundStyle(Ledger.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            if let note {
                Text(note)
                    .font(Ledger.mono(10))
                    .foregroundStyle(Ledger.inkTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let proportion {
                ProportionRule(fraction: proportion, color: proportionColor, showsTrack: false)
                    .padding(.top, 3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 34, alignment: .center)
        .padding(.leading, indent)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

// MARK: - Stamps

/// Verdict stamp for worktrees. SAFE is a vermilion outlined stamp rotated like a
/// rubber stamp; REVIEW is an ink outline; KEEP is plain.
struct VerdictBadge: View {
    let verdict: WorktreeVerdict

    var body: some View {
        Group {
            switch verdict {
            case .safe:
                stamp(Ledger.accent, rotated: true)
            case .review:
                stamp(Ledger.inkSecondary, rotated: false)
            case .keep:
                Text(verdict.label)
                    .font(Ledger.caption())
                    .tracking(1.2)
                    .foregroundStyle(Ledger.inkTertiary)
            }
        }
        .accessibilityLabel("verdict \(verdict.label)")
    }

    private func stamp(_ color: Color, rotated: Bool) -> some View {
        Text(verdict.label)
            .font(Ledger.caption(11))
            .tracking(1.6)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(
                Rectangle()
                    .stroke(color.opacity(0.75), lineWidth: 1)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
            )
            .rotationEffect(.degrees(rotated ? -4 : 0))
    }
}

// MARK: - Proportion rule

/// A 2px ink rule whose filled fraction is the share of the parent. No gradients,
/// no animation beyond the width.
struct ProportionRule: View {
    let fraction: Double
    var color: Color = Ledger.ink
    /// A faint full-width track shows the whole (the parent). Off inside the ledger,
    /// where the row hairline already marks the extent.
    var showsTrack: Bool = true

    var body: some View {
        GeometryReader { proxy in
            let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : 0
            ZStack(alignment: .leading) {
                if showsTrack {
                    Rectangle().fill(Ledger.rule)
                }
                Rectangle()
                    .fill(color)
                    .frame(width: max(clamped, 0.002) * proxy.size.width)
            }
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}

// MARK: - Page furniture

/// Empty state: one centred monospace line, never an illustration.
struct LedgerEmpty: View {
    let text: String
    var detail: String?

    var body: some View {
        VStack(spacing: 6) {
            Text(text)
                .font(Ledger.mono(.callout))
                .foregroundStyle(Ledger.inkSecondary)
            if let detail {
                Text(detail)
                    .font(Ledger.mono(10))
                    .foregroundStyle(Ledger.inkTertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .accessibilityLabel(detail.map { "\(text). \($0)" } ?? text)
    }
}

/// Loading state: "···" in place of a spinner.
struct LedgerMeasuring: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
            Text("···")
                .foregroundStyle(Ledger.inkTertiary)
            Spacer()
        }
        .font(Ledger.mono(.callout))
        .foregroundStyle(Ledger.inkSecondary)
        .accessibilityLabel("\(text) in progress")
    }
}

extension View {
    /// Lay a view out on the ledger page: warm paper, ink text, neutral (ink) tint so
    /// native controls stay monochrome. The vermilion accent is applied per control.
    func ledgerPage() -> some View {
        foregroundStyle(Ledger.ink)
            .tint(Ledger.ink)
            .background(Ledger.paper)
            .scrollContentBackground(.hidden)
    }

    /// The one accent colour, for reclaim/delete controls only.
    func ledgerAccent() -> some View {
        tint(Ledger.accent)
    }
}
