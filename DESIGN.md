# StorageWatch — UI direction: "Terminal Ledger"

Aesthetic: an old accounting ledger printed on warm paper. Information-dense, zero chrome, monospace-first. The distinctiveness lives in type, alignment and one accent colour — navigation and controls stay native macOS (SwiftUI, standard windows, real buttons/menus).

## Tokens (define once, use everywhere)
- Paper: #F5F0E6 (light) / ink #201A14. Dark mode: warm charcoal paper #1E1B17, off-white ink #EDE6D8 — respect prefers-color-scheme.
- Accent: exactly ONE — ledger vermilion #B3401F. Reserved exclusively for: reclaim/delete actions, over-threshold warnings, and the SAFE verdict stamp. Nothing else uses colour.
- Secondary text: ink at 65% opacity (55% measured ~3.7:1 on the light paper and failed the AA hard rule for small text). Tertiary annotations: ink at 55%. Rules: 1px hairlines at ink 15% opacity. No shadows, no rounded cards, no gradients, no icon-in-tinted-circle, no emoji.
- Type: system monospaced font (`.system(.body, design: .monospaced)`) for ALL numerals, paths, sizes, dates; proportional system font only for prose labels and buttons. Tabular figures everywhere numbers appear.

## The ledger row (core component, reused on every tab)
`NAME ················································································································································································································································································································································································································ SIZE  AGE  [action]`
- Left: entry name (proportional). Middle: dot leader filling the gap. Right: fixed-width columns — size (8 chars, right-aligned, e.g. "  8.2 GB"), age ("41d"), then optional action.
- Implement dot leader as a view that fills with "·" glyphs or a baseline-dotted rule — must stay crisp, no clipping at any window width.
- Rows separated by hairline rules; row height generous (~34px) for legibility.

## Per-screen
- **Clean (Quick Clean):** header block like a ledger page top: "RECLAIMABLE — 2026-12-04" small-caps letterspaced, then the grand total as the ONE big moment: 48pt monospaced numeral with "GB" small beside it, vermilion underline rule. Checkbox list of ledger rows (native checkboxes). The Reclaim button: solid vermilion, white text, native shape. After a clean, a receipt line prints at the bottom: "RECLAIMED 33.4 GB · 6 ENTRIES · 12:04" in monospace, ink at 65%.
- **Reclaim Progress (inline takeover of the Clean tab, never a modal):** page top reads "RECLAIMING — 2026-12-04 14:18" with the running total as the same 48pt monospaced numeral and a thin vermilion progress rule under it; `n/N` entries sits opposite with the native ink-outline Cancel button. The queue is one ledger row per entry — `NAME ··· STATUS [bytes]` — status walking `queued → running → done +7.8 GB` (ink) or `FAILED <one-line reason>` (vermilion, the only colour use), with the exact maintainer command or `Move to Trash: <path>` as the row's sub-line once it starts. Under the queue, an "OUTPUT" block tails the last 8 lines of the running command in monospace, auto-scrolled, `···` instead of a spinner. When the run ends the receipt line prints, failed entries are listed with their reasons, and the page stays until dismissed.
- **Caches:** ledger rows grouped by section (PACKAGES / XCODE / BROWSERS / SYSTEM) with small-caps section rules. Safety badge = text stamp "safe"/"review" in 10pt letterspaced caps; "safe" in ink, "review" in vermilion.
- **Worktrees:** rows with repo/branch, size, idle days; verdict as a stamp: SAFE (vermilion outlined stamp, rotated -4°, like a rubber stamp), REVIEW (ink outline), KEEP (plain). Main worktrees indented, no stamp.
- **Explorer:** breadcrumb path as a single monospace line with " / " separators; rows are ledger rows with proportion bar UNDER the row baseline — a 2px ink rule whose filled fraction = share of parent (no gradients, no animation beyond width).
- **Settings:** plain native forms on paper; no cards.
- **Menu bar item (default, `Compact`):** one line of the menu bar's own text — the free-space figure in whole gigabytes with its unit attached (`41 GB`, floored — never rounded up), in the monospaced menu font at the menu bar's own size, not a size below it. No glyph, no second line, nothing small: the legible thing in a real menu bar is a normal-sized line of text. Colour = pressure, said once and across the whole line: **the bar's own label ink at the ink tier and at the amber tier alike**, vermilion only from 90 % used or below the alert threshold. Amber is deliberately not an answer here — a hue across a whole line of text is the orange-on-blue title this style exists to avoid, and label ink is the one ink guaranteed to read on a light bar, a dark bar or a blue wallpaper. The whole title lands at ~40 pt wide.
- **Menu bar item (`Stack`):** two lines in one 38 × 20 pt image — the free-space figure in whole gigabytes drawn big (12 pt monospaced bold, `41`, floored — never rounded up) over the unit it belongs to drawn small (7 pt letterspaced `GB free`), the two centred on each other and placed by baseline so the figure never shifts as the digit count changes. Colour = pressure (ink under 75 % used, amber from 75 %, vermilion from 90 % or below the alert threshold), and **only the caption carries it**: the figure stays the menu bar's own label colour at every tier and the caption is plain secondary ink at the ink tier, so the pair reads on a light bar, a dark bar or a blue wallpaper. The box stays inside the ~22 pt bar and the whole title lands at ~38 pt wide.
- **Menu bar item (`Bar`):** the classic RAM monitor — a slim 18 × 6 pt hairline track = the whole volume, filled left → right with used capacity (1 pt stroke on a centreline inset from the box, fill inset 1 pt to that centreline and stroked over, so the track always reads; 0 % is an empty track and any non-zero share renders at least a 1.5 pt nub), beside the free-space figure in whole gigabytes in the monospaced menu font (` 41 GB`, floored). Only the fill carries the tier's colour: the track stays secondary ink and the digits stay label ink at every tier. Glyph + digits land at ~58 pt wide.
- **Menu bar item (`Disk`):** the same two channels in a glyph alone — a 16 pt disk gauge: hairline drive silhouette (15 × 11 pt) = the whole volume, fill = used capacity rising from the bottom, clipped to the silhouette itself so outline and ink share one corner radius; a platter slot in the top third keeps its clearance band, so it still reads at 100 %, and any non-zero share renders at least 2 pt of ink; under pressure the outline takes the tier's hue too, so the whole glyph shifts. No digits: the exact figures go in the tooltip (`39.5 GB free · 92% used · click for StorageWatch`) and in the first disabled line of the menu (`39.5 GB free of 460.0 GB · 92% used`) — shared by every style. Settings → Menu bar switches between `Compact` / `Stack` / `Bar` / `Disk` / monospaced text (`39.5 GB free`) / the used percent (`92%`); the tier colours live in the glyphs, in the stack's caption and in the compact line at the alert tier, and the `Percent` style is the one text style that takes amber as well as vermilion.

## Delight (max two moments, no more)
1. The SAFE stamp rotated like a rubber stamp.
2. The receipt line after cleaning (printed again when the Reclaim Progress panel closes).

## Hard rules
- One accent colour. If something needs a second signal, use weight or opacity, not hue.
  **One exception, and only in the menu bar:** the gauge's middle tier is amber — a 16 pt
  glyph on a wallpaper has no weight or opacity to spend, so the second hue is the only way
  to say "filling up" before it is an alarm. It is confined to the glyphs and to the stack's
  small line: a style made of text the bar's own size (the default `Compact`) never uses it.
  Inside the window the rule is absolute.
- Never hand-roll buttons/checkboxes/menus — native controls, restyled only via tint/font.
- WCAG AA contrast for ink on paper and vermilion on paper; visible focus rings.
- Empty states: one centered monospace line "nothing to reclaim — disk healthy" style, not an illustration.
- Loading: rows show "···" in the size column while measuring; no spinners.
