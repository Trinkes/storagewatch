# Feature pass: menu-bar "Compact" text mode (new default)

Repo: /Users/trinkes/projects/personal/storagewatch. The Stack mode's 7pt tinted caption is illegible in the real menu bar (user report: "not easy to read", orange-on-blue). Replace Stack as the DEFAULT with a single-line compact text mode:

## Compact mode
- Title: "41 GB" — integer free GB (reuse barFigure formatting), mono, standard menu-bar text size (~the system status font, NOT smaller), color = default label color (adaptive light/dark/wallpaper).
- Tier behavior: neutral at ink AND amber; the whole "41 GB" text turns vermilion ONLY at the alert tier (free < threshold or used ≥90%). No amber text (amber on blue was part of the legibility problem; amber remains only in Bar/Disk glyph modes).
- Width target ~40-45pt.
- Tooltip + dropdown unchanged.
- Settings → Menu bar: Compact (default) / Stack / Bar / Disk / Text / Percent. No stored pref → Compact.

## Verification
- Contact sheet .build/compact-check/: values 0/5/41/128/512 GB × states (neutral, vermilion) composited on light, dark AND mid-blue strips at REAL menu-bar scale (no upscaling) — inspect legibility before finishing.
- Tests: integer figure reuse, amber-does-not-tint-text rule, default = Compact. Existing 150 green.
- swift build -c release && swift test && ./build-app.sh. Never run docker. Only touch this repo.
