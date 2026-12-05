# Feature pass: menu-bar "Bar" mode (new default)

Repo: /Users/trinkes/projects/personal/storagewatch. Add a menu-bar mode inspired by a classic RAM monitor: a horizontal fill bar + text. It becomes the DEFAULT mode. Everything else (tier pure-functions, tooltip, dropdown stats line, update-on-change logic) stays.

## Bar mode
- Glyph: horizontal rounded-rect bar ~28×8 pt @2x — track = 1pt hairline rounded rect (secondary ink, dynamic for light/dark menu bars); fill = used fraction left→right, inset 1.5pt from the track, tier color (ink/amber/vermilion, existing pure functions). 0% = empty track, tiny fractions still show a 2pt nub (same min-fill rule as the cylinder).
- Title = glyph + " 312 GB free" text in the mono menu font (free-space only, ByteFormat.string). Text color: default label color; at vermilion tier the whole title (bar + text) shifts vermilion.
- Settings → Menu bar segmented control becomes: Bar (default) / Disk / Text / Percent. Disk = today's cylinder (renamed from Ring internally is fine; user-facing label "Disk"). Persisted user choice wins; only users with no stored preference get Bar.
- Update cadence unchanged (poll 60 s, redraw only on meaningful change).

## Verification
- Contact sheet again for the bar: fractions 0/.05/.25/.5/.75/1 × 3 tiers × light/dark menu-bar backgrounds → .build/bar-check/; inspect before finishing (min-nub visible, no clipping, tier shift obvious).
- Tests: bar fill mapping incl. nub rule + tier reuse; default-mode = Bar when no stored pref; existing 131 green.
- swift build -c release && swift test && ./build-app.sh green. Never run docker. Only touch this repo.
