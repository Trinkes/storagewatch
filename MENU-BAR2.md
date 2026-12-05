# Feature pass: compact Bar mode v2

Repo: /Users/trinkes/projects/personal/storagewatch. The Bar menu mode is too wide and the all-tier-colored title looks bad on colorful wallpapers. Fix the composition:

- Text: integer GB only — "41 GB" (ByteFormat without decimals, no "free" word; tooltip and dropdown keep the full "41.5 GB free of 460 GB · 91% used"). Text color: standard menu-bar label color ALWAYS (never tier-colored) so it adapts to light/dark bars and colorful wallpapers.
- Bar glyph: slimmer — ~18×6 pt @2x, 1pt track hairline, fill inset 1pt, min nub 1.5pt. Only the fill carries the tier color (ink/amber/vermilion). Track stays neutral secondary ink at all tiers (currently the outline shifts hue at alert — revert to neutral; the fill alone signals).
- Result width target: glyph + " 41 GB" ≈ 55-60 pt total (was ~110).
- Disk/Text/Percent modes unchanged. Update the bar contact sheet check (fractions × tiers on BOTH light and dark menu-bar background strips, plus one row composited over a mid-blue background to verify the neutral-text choice).
- Tests: integer formatting, width math, track-neutral tier behavior. Existing 140 green.
- swift build -c release && swift test && ./build-app.sh. Never run docker. Only touch this repo.
