# Feature pass: menu-bar "Stack" mode (new default)

Repo: /Users/trinkes/projects/personal/storagewatch. Add a two-line stacked text mode for the menu bar and make it the DEFAULT (replacing Bar as default; Bar/Disk/Text/Percent remain selectable).

## Stack mode rendering
- One NSImage drawn as the button's image (height ≤ status bar thickness ~22pt): line 1 = integer free GB ("41") in mono bold ~12pt, standard label color (dynamic light/dark); line 2 = "GB free" ~7pt letterspaced, secondary ink, tinted with the tier color ONLY at amber/vermilion tiers (ink tier = plain secondary). Both lines centered on each other.
- Width target: ~34-40pt total (vs ~58 for Bar v2). Verify with barTitleWidth-style helper.
- Tooltip + dropdown stats line unchanged (full precision).
- Click behavior identical (opens window/menu as today).
- Settings → Menu bar: Stack (default) / Bar / Disk / Text / Percent. No stored pref → Stack.

## Verification
- Contact sheet .build/stack-check/: tiers × free values (0, 5, 41, 128, 512 GB) on light, dark AND mid-blue background strips; check legibility of the 7pt line, vertical fit (no clipping top/bottom), and that the big number never shifts baseline between values. Inspect before finishing.
- Tests: stack figure formatting, tier-tint rule for the small line, default-mode = Stack. Existing 142 green.
- swift build -c release && swift test && ./build-app.sh. Never run docker. Only touch this repo.
