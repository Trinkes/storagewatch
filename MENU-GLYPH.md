# Feature pass: menu-bar icon → filling disk cylinder

Repo: /Users/trinkes/projects/personal/storagewatch. Replace the ring gauge drawing in UI/MenuBarGauge.swift with a classic HDD cylinder that fills from the bottom like a fuel tank. Keep EVERYTHING else: tier pure-functions (ink <75% · amber ≥75% · vermilion ≥90% or below threshold), update-on-change logic, tooltip, dropdown stats line, Settings Ring/Text/Percent (rename Ring option label to "Disk"), trash line, all other behavior.

## Drawing (16pt @2x, same image(fraction:tier:) entry point)
- External shape: rounded-rect "drive" silhouette (wider than tall, ~15×11 pt, corner radius ~2.5) drawn as a 1.2pt hairline outline in secondary ink (tier-colored outline at amber/vermilion tiers so the whole glyph shifts hue, not just the fill).
- Interior fill: bottom-up rectangle clipped to the shape's inner area, height = used fraction (0 → empty outline, 1 → full), filled with the tier color at 100% (ink tier uses ink, not gray).
- Add a 1pt horizontal "platter slot" line near the top third of the outline (classic drive detail) — purely decorative, same stroke as outline.
- 0% and 100% must be visually distinct; 50% must read instantly as half-full. Render a contact sheet: a small test executable or XCTest snapshot writing PNGs of fractions 0/.25/.5/.75/1 × 3 tiers to .build/gauge-check/ and inspect them; confirm distinctness and no clipping.
- Dark menu bars: outline/fill colors must stay legible on both light and dark menu-bar appearances (tier colors already have dark variants; the secondary-ink outline needs a dynamic NSColor).

## Verification
- swift build -c release && swift test green (125 + any new); update tests only where the label/enum changed (Disk vs Ring) — tier math untouched.
- ./build-app.sh (signs automatically), relaunch, confirm the cylinder renders in the menu bar.
- Never run docker. Only touch this repo.
