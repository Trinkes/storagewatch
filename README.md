# StorageWatch

Native macOS menu-bar app that watches free disk space and helps you reclaim it.
Swift 6.3 / SwiftUI + AppKit, Apple Silicon, macOS 26. **No external dependencies** —
stdlib and system frameworks only, built with SwiftPM.

The menu-bar item is a **compact free-space figure** — `41 GB`, one line of the menu bar's own
text at the menu bar's own size and colour, so it reads on a light bar, a dark bar or a blue
wallpaper alike. It stays neutral while there is room and while the disk is only filling up, and
the whole line turns vermilion at the alert tier. A `Stack` style draws the same figure big over
`GB free` drawn small, using the bar's whole height, a `Bar` style puts it beside a slim 18 × 6 pt fill bar, and a `Disk`
style squeezes the two channels into a 16 pt drive silhouette that fills from the bottom, with
no digits at all. Clicking any of them opens the main window with
six tabs: **Clean · Caches · Worktrees · Explorer · History · Settings**.

The interface follows the **Terminal Ledger** theme in [`DESIGN.md`](DESIGN.md): warm
paper, ink, monospaced figures, dot-leader rows and exactly one accent colour
(ledger vermilion, reserved for reclaim/delete actions, over-threshold warnings and the
SAFE verdict stamp). Controls stay native — the theme is applied through colour, font
and alignment, never custom-drawn widgets.

```
swift build -c release      # build
swift test                  # 157 tests, all hermetic (temp dirs + fake mode)
./build-app.sh              # -> dist/StorageWatch.app
./make-dmg.sh               # -> dist/StorageWatch-<version>.dmg
```

---

## Screenshots

| Clean | Caches |
| --- | --- |
| ![Clean](docs/screenshots/clean-light.png) | ![Caches](docs/screenshots/caches-light.png) |
| **Worktrees** | **Explorer** |
| ![Worktrees](docs/screenshots/worktrees-light.png) | ![Explorer](docs/screenshots/explorer-light.png) |
| **History** | **Reclaim panel** |
| ![History](docs/screenshots/history-light.png) | ![Reclaim](docs/screenshots/reclaim-light.png) |

Dark-appearance variants live next to each light image (`*-dark.png`). All six are
generated from the deterministic fake dataset (`STORAGEWATCH_FAKE=1`), so they contain
no real user data — see [Headless verification mode](#headless-verification-mode).

---

## Why it exists

This machine's 460 GB data volume was ~99 % full. The space was not in one obvious
place: it was spread across package-manager caches (`uv` alone was 7.8 GB), Xcode
DerivedData, browser caches, Docker images, and a pile of agent-created git worktrees
that had been merged weeks ago. StorageWatch finds those, sizes them, tells you how
safe each one is to remove, and reclaims them in one action.

## The menu-bar item

The default style is the compact line: the free-space figure in whole gigabytes with its unit
attached, as one line of the menu bar's own text — two channels, one glance:

| Channel | Encoding |
| --- | --- |
| **Figure** | the free space in whole gigabytes — `41 GB` — in the monospaced menu font at the menu bar's own size (13 pt today, never a size below it), floored and never rounded up, so the item never promises room it has not got |
| **Width** | ~40 pt for the example figure — the text alone, with no glyph beside it to pay for |
| **Colour** | the pressure tier, said once and across the whole line: **neutral label ink** under 75 % used **and** from 75 % · **vermilion** from 90 % used **or** below the alert threshold — whichever is worse. Amber is deliberately not an answer here: a hue across a whole line of text is the orange-on-blue title this style exists to avoid |

**Stack** is the two-line version of the same figure: `41` drawn big over `GB free` drawn small,
in 13 pt bold over 9 pt letterspaced mono, centred on each other inside one 44 × 22 pt image so
they cannot drift and the item keeps one steady width. The box is the menu bar's whole height:
the number is top-aligned a point below its ceiling and the caption bottom-aligned a point above
its floor, so neither line is left floating in unused space. The figure stays label ink at every
tier, and only the caption carries pressure — plain secondary ink at the ink tier **and** at the
amber tier, the brighter dark-variant vermilion at alert, in either appearance.

**Bar** is the classic RAM monitor: a slim 18 × 6 pt hairline track that is the whole volume,
filled left → right with used capacity (0 % is an empty track, 100 % a full one, and any
non-zero share shows at least a 1.5 pt nub, so a nearly-idle disk is never mistaken for an
empty one), beside `41 GB`. Only its fill carries the tier's hue — the track stays neutral ink
and the digits stay label ink.

**Disk** is the same two channels squeezed into a glyph and nothing else: a 16 pt drive
silhouette (15 × 11 pt) that is the whole volume, filled from the bottom like a fuel tank
and clipped to the silhouette itself, so outline and ink share one corner radius. A platter
slot sits in the top third and the fill stops short of its clearance band, so a full drive
still reads as a disk — and under pressure the outline takes the tier's hue too, so the
whole glyph shifts.

Amber is the one deliberate exception to the theme's single-accent rule, and it exists only
in the menu bar, only inside the glyphs: at these sizes there is no weight
or opacity to carry a second signal, and the item sits on a wallpaper rather than the ledger's
paper. Inside the window the rule is unchanged — vermilion is still the only colour. The
text styles take no part in the exception at all: the default compact line and the stack's
caption are both neutral until the alert tier puts vermilion on them.

Because the glyph styles cannot carry digits, the exact numbers live where a glyph can point:

- **Tooltip** — `39.5 GB free · 92% used · click for StorageWatch`.
- **First line of the menu** — `39.5 GB free of 460.0 GB · 92% used`, above the purgeable
  and snapshot line.

The compact line, the stack and the bar print a floored whole-gigabyte figure, so they lose
nothing the tooltip does not keep, and clicking any of them behaves exactly as it always has:
the menu opens.

The fill, the colour and the figure are recomputed on every poll (60 s, Settings → Poll
interval), but the status item is only touched when something the eye can see actually changes
— the style, the tier, the rounded percentage, and for the three styles that print a figure, that
figure. A poll that moves the needle inside one gigabyte leaves the item alone, so it never
flickers.

**Settings → Menu bar** switches the item between six styles:

| Style | Shows |
| --- | --- |
| **Compact** (default) | `41 GB` — the figure and its unit as one line of the menu bar's own text, neutral until the alert tier turns the whole line vermilion |
| **Stack** | `41` over `GB free` — the figure big, the unit small, both filling the bar's height; the caption neutral until alert turns it vermilion |
| **Bar** | the fill bar plus `41 GB` |
| **Disk** | the 16 pt cylinder above — fill = used capacity, colour = pressure, no digits |
| **Text** | `39.5 GB free` in monospaced text — what the app shipped with |
| **Percent** | `92%`, in the same tier colours |

The choice is persisted in the app's settings JSON (`menuBarStyle`), so a style you picked
survives the change of default; only a file with no `menuBarStyle` key at all — one written
before the gauge existed — falls through to the compact line, and one written by the ring-gauge
builds (`"ring"`) still selects the cylinder.

## What it scans

| Source | Examples | Tier |
| --- | --- | --- |
| Package managers | `uv`, `pip`, `poetry`, `npm`, `pnpm`, Homebrew, Go build cache, Cargo registry | safe |
| Xcode | DerivedData, CoreSimulator caches | safe |
| Xcode | iOS Device Support symbols | review |
| Browsers / apps | Chrome cache (safe), Safari cache, Playwright, Cypress, Puppeteer, Hugging Face, VS Code cached VSIX | mixed |
| `~/Library/Caches` | per-app breakdown, top 30 by size | review |
| Docker | dangling images (`docker image prune -f`) | safe, needs daemon |
| Trash | `~/.Trash` | review — **open only, never emptied** |
| Git worktrees | linked worktrees under the configured scan roots | SAFE / REVIEW / KEEP |

Every entry carries a measured size (`du -sk`), a last-modified date, and the exact
command (or Trash operation) that would remove it.

The Clean page header also prints the Trash as its own ledger line —
`TRASH ······ 1.8 GB · Open` — measured by the same scan, never a second one. Its only
action is `Open` (Finder); a refusal prints `no access` with `Grant…` instead (reading
`~/.Trash` needs Full Disk Access, so on a machine without it the line says that rather
than inventing a size), and an empty Trash prints `empty` with no action at all. Nothing on
that line deletes anything: StorageWatch never empties the Trash.

### Personal folders are opt-in

macOS asks you once per app before it may read `~/Desktop`, `~/Documents`, `~/Downloads`
or `~/Music`. All four are **off** by default — **Settings → Protected folders** — so
StorageWatch never raises a prompt on its own: a switched-off subtree is skipped before
anything reads it, and the Explorer prints the folder as `off — enable` rather than a
size. Switch one on and it is scanned like anywhere else. Everything under `~/Library`
is always scanned; those caches are what the app is for.

### When macOS says no

A size scan distinguishes three results — measured, **refused**, missing. A refused path
prints `no access` in secondary ink with a sub-line naming the pane that can change the
answer (*grant in System Settings → Privacy & Security → Files and Folders*, or
*… → Full Disk Access* for a domain only FDA can reach) and a `Grant…` button that opens
exactly that pane. The refusal is remembered for the rest of the run, so the same folder
is never scanned — and never re-prompted — again until you press **Rescan**, the one
action that clears the memory. An unmeasured row is never offered for reclaim: the app
will not delete what it could not read.

## Worktree verdicts

Repositories are discovered under the scan roots (default `~/projects`, `~/src`,
`~/dev`, `~/work`, `~/.claude/worktrees`, `~/.cursor/worktrees`, `~/.codex/worktrees`)
to a depth of 4, skipping noise directories (`node_modules`, `build`, `.venv`…).
For each repository `git worktree list --porcelain` enumerates the worktrees; for each
**linked** worktree (main checkouts are listed as `KEEP` and not measured):

- `git status --porcelain` → dirty?
- `git merge-base --is-ancestor HEAD <default>` → merged
- `git cherry <default> HEAD` all `-` → squash-merged
- `git log -1 --format=%ct` → idle time
- `locked` / `prunable` lines from the porcelain record

**SAFE** = clean **and** (merged or squash-merged) **and** not locked **and** not
prunable **and** idle for more than `staleDays` (default 7, configurable, injectable in
tests). Anything else is **REVIEW** with a human-readable reason. Main worktrees are
always **KEEP** and are never offered for removal.

Removing a worktree: **`FileManager.trashItem` on the directory first, then
`git worktree prune` in the main repository.** The order is deliberate —
`git worktree remove` deletes the directory permanently, which would violate the app's
safety model, so it is never used. REVIEW items additionally require typing `REMOVE`
before the button enables.

## Reclaiming (live progress panel)

The confirmation sheet lists every item, its size and the exact command or path involved.
Confirming does **not** block the window: the Clean tab is taken over by the **Reclaim
Progress panel**, which runs the items strictly one after another (predictable, safe) and
reports as it goes:

- **Header** — `RECLAIMING — 2026-12-04 14:18`, the running total as the page's one big
  monospaced numeral, `n/N` entries processed, and a thin vermilion progress rule.
- **Queue** — one ledger row per entry: `NAME ··· STATUS [bytes]`. Status walks
  `queued → running → done +7.8 GB` (ink) or `FAILED <one-line reason>` (vermilion);
  cancelled runs also print `skipped`. Once an entry has started, its sub-line names the
  exact operation — the maintainer command (`uv cache clean`) or `Move to Trash: <path>`.
- **Output** — a sub-panel tailing the last 8 lines of the command that is running,
  monospaced and auto-scrolled.
- **Cancel** — a native ink-outline button: it finishes the entry in flight, skips the
  rest, then prints the receipt with what was actually reclaimed.
- **Receipt** — on completion the panel prints `RECLAIMED 33.4 GB · 6 ENTRIES · 12:04`,
  lists failed entries with their reasons, and stays until dismissed; dismissing returns
  to a refreshed Clean tab.

The panel drives the same per-item step as the CLI (`ReclaimEngine.perform`), so there is
exactly one code path that deletes anything. In fake mode the steps are simulated —
0.3–1 s per entry with synthetic command output and no subprocesses, no deletes — so the
panel is demoable and screenshotable anywhere.

## History

The **History** tab plots the disk's recent past: a free-space trend on top, then every
cleaning run in the log, newest first. It is strictly
read-only: the only writer of `history.json` is a reclaim run, and nothing in this tab
mutates or clears the log.

- **Trend** — a 2px line of free space across the stored samples, with the ledger's own
  monospace min/max and date stamps around it. Wherever free sat at or below the alert
  threshold the line turns vermilion — the only colour on the page. Empty state:
  `no samples yet — first one lands at next launch or reclaim`.
- **Header** — `HISTORY — 4 RUNS`, the total reclaimed as the page's one big monospaced
  numeral, and `avg 6.7 GB per run · last 2026-12-01`. A run counts as the `df` delta it
  captured (`bytesMeasured`) when there is one, otherwise what its items claimed
  (`bytesClaimed`) — the same preference `HistoryStore.totals()` uses, so this header and
  the Clean tab's "Reclaimed so far" always agree.
- **Rows** — one ledger row per run: `2026-12-04 · 14:29 ······ 6 items +33.4 GB`, with
  `free 6.1 → 39.5 GB` to the right of the delta when both stamps exist, and a 2px ink rule
  under the baseline sized by the run's share of the largest run. A run that reclaimed
  nothing prints `+0 B` in secondary ink — it is not a failure, so it never takes the accent.
- **Expansion** — rows disclose in place (native `DisclosureGroup`) to one sub-row per item:
  name, bytes, a `cmd` / `trash` method stamp, and `FAILED <reason>` in vermilion.
- **Footer** — `LOG: <path to history.json>` with a Reveal button.
- **Empty** — one centred line: `no runs yet — reclaim something`.

Reading is tolerant: an older or partial line still loads (missing keys fall back to neutral
defaults, epoch stamps are accepted, a record that is not a run at all is skipped instead of
hiding the rest of the log). The written format is unchanged.

## Trend sampling

The trend is built by a background sampler that appends one line to
`~/Library/Application Support/StorageWatch/samples.jsonl`:

```json
{"t":1796390000,"free":21640000000,"items":{"uv":7800000000,"/Users/you/projects/feature":2900000000}}
```

- **What it stores** — free space plus the size of every tracked item: each `CacheCatalog`
  entry that exists and is non-empty (keyed by id) and each *linked* worktree (keyed by
  path). Zero-size, missing and main-checkout entries are skipped. Per-item graphs are a
  later revamp; the sizes are recorded now so the history exists when they land.
- **When it samples** — (1) at launch when the newest sample is older than the interval,
  (2) on a repeating timer while the app runs, (3) immediately after any reclaim finishes,
  and (4) on demand with `--sample-now`.
- **How often** — **Settings → Trend sampling → Sample every**: 6h · 12h · 24h · off
  (default 12h).
- **How it stays cheap** — a sample reuses the existing size scan (`du` over the cache
  catalog and the worktrees), never the Explorer walk, and never runs on the main thread.
  If a scan is already in flight the pass is skipped rather than stacked, so samples never
  pile up on each other.
- **Retention** — samples older than 730 days are dropped when a new one is appended.
  Corrupt lines are skipped on read, exactly like the history log.

## Safety model

1. **Everything the app deletes goes to the Trash** via
   `FileManager.trashItem(at:resultingItemURL:)`. There is no `rm`, no `removeItem`, and
   no `NSWorkspace.performTrashOperation` shortcut anywhere in the codebase.
2. **The Trash is never emptied.** The Trash row only offers “Open Trash”.
3. **One exception, by design:** package managers clean themselves with their own
   supported commands (`uv cache clean`, `brew cleanup -s`, `npm cache clean --force`,
   `pnpm store prune`, `poetry cache clear --all pypi`, `go clean -cache`). Those delete
   permanently rather than via the Trash. If you prefer the conservative path, turn on
   **Settings → “Always use the Trash (skip maintainer commands)”** and every cache is
   trashed instead. If a maintainer command fails, the fallback is a Trash move, not a
   forced delete.
4. **Nothing is deleted without a confirmation sheet** that lists each item, its size and
   the exact command or path involved. The run that follows is visible end to end in the
   Reclaim Progress panel (see above).
5. **`review` items never appear in the one-click list.** They must be cleaned
   individually.
6. **Nothing that was not measured is offered.** A `no access` or `off — enable` row
   carries no size, so it is never reclaimable — the app will not delete a folder it could
   not read, and it will not ask twice for one it was refused (see
   [When macOS says no](#when-macos-says-no)).
7. **Every subprocess is bounded.** Informational probes (`git`, `brew`, `docker`,
   `tmutil`) use a **5 s** timeout; the Docker probe is what keeps the scan alive when
   the daemon is unreachable — it degrades to a zero-size entry with a note instead of
   hanging. Two budgets are deliberately larger, because 5 s would produce false
   negatives on this machine: `du` gets 120 s (measuring `~/Library/Caches` takes ~14 s)
   and read-only `git` queries get 15 s (`git status` on a large tree exceeds 5 s).
   Timeouts escalate SIGINT → SIGTERM → SIGKILL, so a wedged child can never stall a scan.

## Headless verification mode

```sh
StorageWatch --dump-json                 # full report, exit 0
StorageWatch --scan worktrees            # one section
StorageWatch --scan caches
StorageWatch --scan quickclean
StorageWatch --scan disk
StorageWatch --dump-json --compact       # single line
StorageWatch --dump-json --limit 10      # cap the generic ~/Library/Caches breakdown
StorageWatch --dump-json --stale-days 30
STORAGEWATCH_FAKE=1 StorageWatch --dump-json
StorageWatch --screenshot clean /tmp/sw_clean.png   # -> sw_clean-light.png + -dark.png
STORAGEWATCH_FAKE=1 StorageWatch --screenshot reclaim /tmp/sw_reclaim.png
STORAGEWATCH_FAKE=1 StorageWatch --screenshot history /tmp/sw_history.png
StorageWatch --samples                   # newest 20 trend samples, exit 0
StorageWatch --sample-now                # record one trend sample now and print it
```

### Visual verification (`--screenshot`)

```sh
StorageWatch --screenshot <tab> <path.png>
# <tab> = clean | caches | worktrees | explorer | history | settings | reclaim
```

Hosts the themed window content (tab strip, ledger rows, status bar) in an offscreen
`NSWindow`, lays it out, and writes the PNG twice — `<path stem>-light.png` and
`<path stem>-dark.png` — so both appearances of the Terminal Ledger theme
(`DESIGN.md`) are covered. The written paths are printed on stdout and the process
exits `0`. Add `STORAGEWATCH_FAKE=1` for a reproducible dataset with no disk reads or
subprocesses; without it the tabs show a real scan, so it takes as long as
`--dump-json`. It needs a window-server session (a normal logged-in GUI user) and never
opens a Dock icon, activates the app or touches the filesystem beyond writing the two
images. The `history` screen in fake mode seeds four cleaning runs and a 60-day trend into
scratch files, so the published screenshots show the trend without touching the real
`history.json` or `samples.jsonl`. Bad tab or missing argument → exit `64` with the usage
text; a render that produces nothing → exit `1`.

`reclaim` is not a tab: it renders the Clean page taken over by the live Reclaim Progress
panel, frozen mid-run — three entries `done`, one `running` with its output already
tailed, the rest `queued`. No run is started, so nothing is deleted in either mode; with
`STORAGEWATCH_FAKE=1` both the dataset and the streamed output are deterministic.

`history` is a real tab, but fake mode gives it its own seeding: four plausible runs (one
with a failed entry, one that reclaimed nothing) are written to a scratch log under the
system temp folder and one row is disclosed, so the frame is reproducible without ever
touching `~/Library/Application Support/StorageWatch/history.json`. In real mode the tab
lists the user's own log — read-only, it never writes or clears it.

`--dump-json` schema (extra fields are additive; `disk` uses the short names
`total` / `free` / `purgeable`):

```jsonc
{
  "disk":       { "total": 0, "free": 0, "purgeable": 0, "volumeName": "", "mountPoint": "", "snapshotCount": 0 },
  "caches":     [ { "id": "", "name": "", "path": "", "paths": [], "bytes": 0, "safety": "safe|review",
                    "lastModified": "ISO8601", "cleanerKind": "", "cleanCommand": [], "requiresDaemon": false,
                    "exists": true, "note": "" } ],
  "worktrees":  [ { "path": "", "repo": "", "branch": "", "sizeBytes": 0, "dirty": false,
                    "merged": "merged|squashMerged|unmerged|unknown", "verdict": "safe|review|keep",
                    "reason": "", "idleDays": 0.0, "locked": false, "prunable": false,
                    "isMain": false, "headCommitDate": "ISO8601" } ],
  "quickClean": { "items": [ { "id": "", "kind": "cache|worktree|docker", "name": "", "path": "",
                               "paths": [], "bytes": 0, "detail": "", "command": [], "requiresDaemon": false,
                               "repo": "" } ],
                  "totalBytes": 0, "localSnapshotCount": 0, "localSnapshots": [], "dockerAvailable": false },
  "meta":       { "generatedAt": "ISO8601", "fake": false, "version": "", "durationMS": 0, "machine": "" }
}
```

### Fake mode

`STORAGEWATCH_FAKE=1` (or `--fake`) makes every scanner return an in-memory dataset —
no subprocesses, no disk reads — so the UI and the JSON contract can be exercised on a
clean machine or in CI. The fake dataset mirrors the shape of a real developer home
(uv 7.8 GB, DerivedData 2.2 GB, npm 720 MB, dangling images, and a spread of worktree
verdicts including SAFE, REVIEW and KEEP), four cleaning runs for the History tab, and a
60-day trend of 32 samples ending below the alert threshold so the trend line has a dip to
show, and a 1.8 GB Trash for the Clean header line. Fake mode also simulates a reclaim run: each
entry takes 0.3–1 s and prints synthetic command output, and nothing is deleted — that is
what makes the Reclaim Progress panel demoable and screenshotable.

## Install & build

Requirements: Apple Silicon, macOS 26, Xcode command-line tools (Swift 6.3+). No other
dependencies.

```sh
./build-app.sh              # -> dist/StorageWatch.app
./make-dmg.sh               # -> dist/StorageWatch-<version>.dmg
```

Or from the DMG / built app:

```sh
mkdir -p ~/Applications
cp -R dist/StorageWatch.app ~/Applications/
open ~/Applications/StorageWatch.app
```

`LSUIElement` is set, so there is no Dock icon: look for the free-space title in the
menu bar. The window opens from the menu (“Open StorageWatch”). History is appended to
`~/Library/Application Support/StorageWatch/history.json` and settings to the standard
`UserDefaults` domain for `pt.trinkes.storagewatch`.

### Unsigned build

Releases are **ad-hoc signed** (no Developer ID notarization), so Gatekeeper blocks the
first launch. Open it once with **right-click → Open** in Finder, or strip the
quarantine flag from the command line:

```sh
xattr -d com.apple.quarantine ~/Applications/StorageWatch.app
```

After that first launch the app opens normally.

## Privacy

- **What it reads:** free-space stats for your boot volume, and metadata (`du`, `stat`,
  read-only `git` queries) for the locations it scans — the cache catalog
  (`~/Library/Caches`, `~/.cache`, `~/.npm`, Xcode folders, etc.), the Trash, git
  worktrees under the scan roots configured in Settings, and any directory you browse in
  the Explorer. It reads names, sizes and dates; it never reads file *contents*.
- **What it does not read:** `~/Desktop`, `~/Documents`, `~/Downloads` and `~/Music` stay
  untouched until you opt them in (**Settings → Protected folders**), so the app raises no
  access prompt by itself. If you decline a prompt, that folder is left alone for the rest
  of the run and the row says `no access` with a `Grant…` shortcut.
- **What it deletes:** everything it removes goes to the **Trash** — nothing is deleted
  permanently — with one opt-out: package-manager maintainer commands (`uv cache clean`,
  `brew cleanup`, …) clean permanently by design. Turn on **Settings → “Always use the
  Trash (skip maintainer commands)”** to route every removal through the Trash.
- **Where it goes:** all scanning is **local**. The app makes no network requests and
  uploads nothing; the only files it writes are its own history log, its trend sample log,
  its settings, and whatever you explicitly choose to reclaim.

## Architecture

```
Package.swift                     SwiftPM executable + test target (Swift 6 language mode)
build-app.sh                      assembles dist/StorageWatch.app (Info.plist, icon, ad-hoc signature)
make-dmg.sh                       wraps the built app in dist/StorageWatch-<version>.dmg
Sources/StorageWatch/
  main.swift                      entry point: headless modes first, then NSApplication
  Util/Paths.swift                ~ expansion, canonical paths, byte formatting
  Util/Shell.swift                bounded subprocess runner, tool lookup, blocking/parallel helpers
  Util/SizeMeasurer.swift         du -sk (+ du -k -d 1) with a native enumerator fallback,
                                  classifying measured / denied / missing
  Models/Models.swift             DiskStats, CacheEntry, WorktreeInfo, QuickCleanReport, ScanReport, …
  Models/Access.swift             access states, protected-folder policy, System Settings panes
  Models/AppSettings.swift        persisted settings
  Services/DiskMonitor.swift      statfs/resourceValues stats + Trash gateway
  Services/CacheCatalog.swift     the catalog + measurement
  Services/WorktreeService.swift  discovery, porcelain parsing, verdicts, removal
  Services/QuickClean.swift       aggregation + ReclaimEngine (the one delete path)
  Services/ReclaimQueue.swift     live queue: per-item steps, streaming, cancel, receipt
  Services/ExplorerService.swift  lazy size browser + in-memory cache
  Services/ScanGate.swift         session memory of refusals + the gate in front of every scan
  Services/OnboardingStore.swift  first-launch flags in UserDefaults
  Services/HistoryStore.swift     append-only JSON log
  Services/HistoryLedger.swift    History tab view-model: totals, shares, row mapping
  Services/SampleStore.swift      append-only JSONL trend log + the sampler and its gates
  Services/TrendSeries.swift      trend view-model: normalisation, axis labels, threshold colour
  Services/TrashRow.swift         the Clean header's Trash line: measured / no access / empty
  Services/ReportBuilder.swift    the report shared by CLI and GUI
  Services/Fake.swift             fake dataset
  Services/Notifier.swift         UNUserNotification with NSUserNotification fallback
  UI/                             AppModel + six SwiftUI tabs + NSStatusItem/AppDelegate
    Ledger.swift                  Terminal Ledger tokens (paper/ink/vermilion, fonts,
                                  dot leaders, ledger rows, stamps) — see DESIGN.md
    MenuBarGauge.swift            the menu-bar gauge: tier decision, fill mapping for the bar
                                  and the cylinder, the stack's layout, the compact line's ink
                                  and width, drawn glyphs, title, tooltip and dropdown strings
    AccessControls.swift          `Grant…` and `Enable` row controls
    ReclaimPanel.swift            live Reclaim Progress panel (queue, output, cancel)
    HistoryTab.swift              read-only run log + the free-space trend line: header, disclosing
                                  ledger rows, log footer
    Screenshot.swift              offscreen renderer behind --screenshot (both appearances)
Tests/StorageWatchTests/          157 tests
```

The GUI and `--dump-json` call the same services, so the headless output is a faithful
view of what the window shows.

## Tests

`swift test` — 157 tests, ~3 s, all hermetic:

- **WorktreeServiceTests** — real throwaway repositories in `FileManager.temporaryDirectory`
  (with `HOME` sandboxed and `GIT_CONFIG_NOSYSTEM=1`): merged→SAFE, dirty→REVIEW,
  unmerged→REVIEW, squash-merged→SAFE, locked→REVIEW, missing/prunable→REVIEW,
  main→KEEP, the idle gate (injectable `staleDays`), porcelain parsing, `node_modules`
  skipping, and trash-then-prune removal through an injected trash operation.
- **CacheCatalogTests** — every template expands, ids are unique, missing paths measure 0
  and drop out of quick-clean totals, present paths are measured, the generic breakdown
  neither double-counts named entries nor exceeds its limit, `du`/Docker size parsing.
- **QuickCleanTests** — aggregation maths, tier filtering, Trash exclusion, Docker
  tiering, command-vs-Trash policy, worktree items carrying their repository.
- **HistoryAndReclaimTests** — history write/read round-trip, append-only growth,
  corrupt-file tolerance, outcome arithmetic.
- **SampleStoreTests** — the trend log: JSONL round-trip, the exact one-line-per-sample
  shape with an epoch-seconds stamp, corrupt-line tolerance, the 730-day retention trim, and
  the fake 60-day seed (30+ samples, one contiguous dip below the alert threshold).
- **TrendSamplerTests** — the interval gate (fresh → skip, due → write, off → never), the
  never-stack rule (a pass is not re-entered, a running scan makes the source answer nil),
  the reclaim trigger wired through `ReclaimQueue` with a fake stepper, which items a sample
  carries, and settings carrying (and tolerating the absence of) the interval.
- **TrendSeriesTests** — the trend view-model: unit-space mapping, flat and single-sample
  series, the below-threshold colour decision, segments joining up, points→path scaling,
  the threshold rule, axis labels and duplicate-stamp collapsing.
- **HistoryLedgerTests** — the History tab's view-model: measured-over-claimed totals,
  average per run, newest-first ordering and share-of-largest rules, `+0 B` for a run that
  reclaimed nothing, one-line failure reasons, `cmd`/`trash` method stamps, the tolerant
  decode (partial lines, epoch stamps, wrong types, a stray record among good ones), the
  unchanged on-disk keys, and the empty-state logic.
- **ReclaimQueueTests** — the live panel's state machine: rows walking
  `queued → running → done`, failures collapsing to one `FAILED` line, and cancel
  finishing the entry in flight while skipping the rest (injected steppers, fake-mode
  delays shortened, so nothing is deleted and no subprocess runs).
- **ReclaimStreamingTests** — a maintainer command's stdout arrives line by line, echoed
  command first.
- **ShellTests** — the timeout guarantee (a 30 s `sleep` is killed at its budget),
  stdout/stderr/exit capture, 20 000-line output without pipe deadlock, missing binaries
  reported as values, and the concurrency cap.
- **MenuBarGaugeTests** — the menu-bar gauge: the tier boundaries (74.9 %/75 %, 89.9 %/90 %,
  the alert threshold one byte either side, and the worse of the two conditions winning),
  the fill mapping (0 % → nothing, 100 % → a full tank, monotonic, clamped, NaN-proof), the
  minimum band a non-zero share always renders, and the geometry that keeps the outline, the
  tank and the platter slot inside 16 pt,
  the three tier colours being three hues that each resolve per appearance, the tooltip and
  dropdown strings that keep the exact numbers, the redraw signature that gates the
  no-flicker rule, the glyph painted offscreen in both appearances (16 pt, non-template, and
  the pixels it lays down really are the tier's colour), a contact sheet of 5 fractions ×
  3 tiers × 2 appearances written to `.build/gauge-check/` and asserted pixel by pixel
  (every step distinct, 50 % measured as half the tank, the slot still reading at 100 %,
  nothing clipped at the box edge),
  and the `menuBarStyle` settings key round-tripping, defaulting to the compact line, decoding the
  ring builds' `"ring"` and tolerating a blob written before it existed — while a style a
  user did pick always beats the default. The `Compact` style is checked the same way: its
  figure (the `Bar` style's own integer string, unit attached, floored, on `ByteFormat`'s unit
  ladder), the ink rule that keeps the whole line neutral at the ink and amber tiers and turns it
  vermilion only at alert, the title itself (one line, monospaced, at the menu bar's own 13 pt,
  ~40 pt wide for `41 GB`), the redraw gate moving with the figure it prints, and a contact sheet
  — the figures 0/5/41/128/512 GB in the two states the style has, on light, dark and mid-blue
  strips, one PNG per cell per surface plus a sheet per appearance in `.build/compact-check/` —
  drawn and asserted at the menu bar's **real scale (1 px per point, no upscaling)**, because the
  claim being checked is legibility at the size the bar actually gives a title: real ink of the
  promised hue landed, the amber tier renders a pixel-identical picture to the ink tier, no
  pixel of amber or of the wrong hue appears at any tier, and nothing is clipped by the bar's
  thickness. The `Stack` style is checked the same way: its
  figure (whole gigabytes, digits alone, floored, never stepping off the gigabyte ladder the
  caption names), the caption itself, the tint rule that keeps the figure on label ink and the
  caption neutral straight through the amber tier — only alert tints it, and with the brighter
  dark-variant vermilion in either appearance — its geometry (the bar's whole 22 pt box, the
  figure top-aligned and the caption bottom-aligned a point in from their edges, both baselines
  placed by the box alone, the whole title landing at ~44 pt with the 512 GB case inside 46),
  the non-template image that says the figure
  out loud for VoiceOver, the redraw gate also moving with the figure it prints, and two
  contact sheets — 3 tiers × the figures 0/5/41/128/512 GB on light, dark and mid-blue strips,
  one PNG per cell per surface plus a sheet per appearance in `.build/stack-check/`, drawn at 4×
  so the layout can be read (the 9 pt caption carrying real ink of the promised hue, the block clear of
  every edge of its box, the figure's ink on the same rows for every value, and no tier hue
  above the figure's baseline) — and the same grid again in `.build/stack2-check/` at the menu
  bar's **real scale (1 px per point, no upscaling)**, because the claim being checked there is
  that the caption reads at the size the bar actually gives a title: real ink of the promised hue
  landed, no pixel of amber appears at any tier, the vermilion sits on the caption and nowhere
  above the figure's baseline, and the block stays clear of the bar's ceiling and floor at every
  value. The `Bar` style is checked the same way: its slim
  18 × 6 geometry (hairline inset from the box, fill inset to the hairline's centreline, nub
  fitting the band), its left-to-right fill mapping sharing the cylinder's fraction function
  and its 1.5 pt minimum, the whole title's width math (glyph + `41 GB` landing at 55–60 pt,
  under half what it was), the integer figure itself (floored, unit ladder intact), the track
  and digits staying neutral at every tier, the free-space title in the menu font, the redraw
  gate also moving with the figure it prints, and a second contact sheet — 6 fractions ×
  3 tiers × 2 appearances plus a mid-blue title composite per appearance, in
  `.build/bar-check/` — asserted pixel by pixel (the nub visible at 2 %, 50 % measured as half
  the band, the track never taking the tier's hue, the digits over blue never taking it
  either, nothing clipped at the box edge).
- **TrashRowTests** — the Clean header's Trash line: a measured Trash printing its size with
  one `Open` action, a refusal printing `no access` with `Grant…` and the right System
  Settings pane, an empty (or absent) Trash printing `empty` with no action at all, and the
  fake dataset carrying the 1.8 GB Trash the published screenshot shows.
- **ReportSchemaTests / CLITests / ExplorerTests** — the published JSON schema, argument
  parsing, settings persistence, Explorer ordering/breadcrumbs/cache invalidation.
- **SizeDenialTests** — the three-way classification every scan makes: real `du`/`ls`
  refusal wording (and what is *not* a refusal), a genuinely unreadable directory
  (`chmod 000`) measuring as denied rather than `0 B`, depth-one listings that keep the
  readable child and name the refusal, missing paths staying missing, and a measured path
  never being remembered as a refusal.
- **ScanDenialCacheTests** — the session memory: one refusal per path (a counting
  measurer proves `du` runs once across three scans, twice after a Rescan), refusals
  covering whole subtrees, a refused cache path becoming a `no access` row that quick
  clean never offers, and the `access` key in the published schema with an older dump
  still decoding as measured.
- **ProtectedFolderTests** — the four personal folders off by default and blocking their
  subtree (including the `/System/Volumes/Data` route), opting one in, settings persisting
  the toggles and tolerating a blob written before they existed, the Explorer showing
  `off — enable` without measuring a byte, and worktree discovery never walking a
  switched-off folder.
- **AccessStateTests / OnboardingTests** — the row wording, `Grant…` routing between the
  Files and Folders and Full Disk Access panes, the preflight state order, and the
  first-launch line showing exactly once ever.

No test reads the real `~` caches, deletes real files, touches the real Trash, or runs
`docker`.

## Known limitations

- A refusal is remembered **per run**, not on disk. That is deliberate: the next launch
  gets one fresh attempt, so a folder you granted in System Settings starts being measured
  without a restart-in-day delay — and a path that was merely busy once is never
  blacklisted forever.
- The trend plots free space only. Per-item sizes are recorded in every sample, but the
  per-item graphs are a later revamp.
- Main worktree directories are not measured (the spec gathers per-worktree detail for
  linked worktrees only), so `worktrees[].sizeBytes` is 0 for `KEEP` rows and
  `totalBytes` is the linked-worktree total.
- `lastModified` is the directory's own mtime (one `stat`), not the newest mtime inside
  it — cheap, but a directory whose children changed will look stale.
- Local Time Machine snapshots are reported for information only; purging them is the
  system's job (`tmutil` is never asked to delete anything).
- Docker sizes come from `docker image ls`, which reports virtual rather than on-disk
  size; the real reclaim from a prune is usually smaller because of shared layers.
- The Explorer measures one directory level at a time with `du -sk` per child, so a
  huge tree (e.g. `/System/Volumes/Data`) takes tens of seconds for its first page.
- `UNUserNotificationCenter` requires the bundled, signed app; a bare `swift run`
  binary falls back to the deprecated `NSUserNotification` API.

## License

Released under the **MIT License** — see [LICENSE](LICENSE).
