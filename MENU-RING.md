# Feature pass: compact menu-bar ring gauge

Repo: /Users/trinkes/projects/personal/storagewatch. Replace the wide text menu-bar title ("39.5 GB free") with a single ~16pt ring glyph encoding two channels.

## Design
- NSImage (template-off, custom-drawn, 16×16 pt @2x): background ring = full circle hairline (secondary ink / menu-bar-appropriate gray, ~1.5pt); foreground arc = used capacity, clockwise from 12 o'clock, ~2pt stroke, rounded caps.
- Color tiers (pure function of free bytes + threshold): ink when used < 75% · amber when ≥ 75% and free ≥ threshold · vermilion #B3401F (dark: #D9663F) when free < alert threshold. Amber is a deliberate menu-bar-only exception to the one-accent window rule — note this in a code comment.
- Update on every DiskMonitor poll (60 s) — arc angle + color recomputed, no flicker (only reassign image when tier or rounded percentage changed).
- Tooltip (button.toolTip): "39.5 GB free · 91% used · click for StorageWatch".
- Menu dropdown gains a first disabled line with the exact numbers (free / total / used %) so nothing is lost by dropping the text.
- Settings → Menu bar: segmented option "Ring (default) / Text / Percent" — Text keeps today's behavior, Percent shows "91%" mono text with the same tier colors. Persist in AppSettings.

## Verification
- Tests: tier function boundaries (74.9/75%, threshold ±1 byte), arc angle mapping (0%→0, 100%→full, monotonic), settings round-trip for the new key. Existing 104 stay green.
- swift build -c release && swift test && ./build-app.sh green (signs with Apple Development automatically).
- Manual check: launch app, confirm ring renders in the menu bar in both light and dark menu-bar appearances (screenshot the top-right screen region with screencapture -R if permitted; otherwise state it was visually confirmed by running).
- Never run docker. Only touch this repo.
