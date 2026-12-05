# Feature pass: Stack mode legibility v2 (bigger caption)

Repo: /Users/trinkes/projects/personal/storagewatch. User feedback on the Stack menu mode: the small "GB free" caption is still hard to read and there is unused vertical space in the menu bar. Fix the Stack composition:

- Use the full status-bar height: big number 13pt bold mono (was 12), caption 9pt (was 7) with slightly reduced letterspacing so it still fits ~40pt width. Recompute baselines so both lines breathe (number top-aligned with 1pt inset, caption bottom-aligned with 1pt inset).
- Caption color: neutral secondaryLabel at ink AND amber tiers; vermilion tint ONLY at alert tier, and at alert use the brighter dark-variant vermilion (#D9663F) regardless of appearance so it holds contrast on colored menu bars.
- Width check: 512 GB case must stay ≤ ~46pt.
- Bar/Disk/Text/Percent/Compact modes untouched; default mode unchanged.
- Contact sheet .build/stack2-check/: values 0/5/41/128/512 × tiers on light, dark and mid-blue strips at real scale; verify caption legibility + vertical fit (no clipping) before finishing.
- Tests: updated font/baseline constants, caption tint rule (amber no longer tints), width bound. Existing 155 green.
- swift build -c release && swift test && ./build-app.sh. Never run docker. Only touch this repo.
