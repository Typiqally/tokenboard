# Tokenboard Design

## Product feel

Tokenboard should feel simple, transparent, professional, native, and lightweight. It answers one question — how did my working day with coding agents go? — at a glance, and explains where every number came from without becoming an analytics dashboard.

The approved direction is **B — Workday** (design session `work-performance`, round 4): one popover centred on a single local day. There is no History window, no Settings window, and no decorative artwork.

## Surface model

### Menu bar

- Shows the Tokenboard dial (an 18 × 18 pt template glyph) and one value chosen in ⚙︎ → Menu Bar Shows: today's **estimated focus** (default), **tokens**, or **API equivalent**.
- Shows an hourglass instead of `0` while the first local records are still being parsed, and a warning triangle with `Unavailable` on failure.
- Uses a real `0m` / `0` only after an import has completed with no activity today.

### Popover

- Native transient `NSPopover`, 350 pt wide; its height follows the SwiftUI content. It opens without an entrance animation and dismisses on a click outside or Escape.
- **Header:** `‹ Today ›` day navigation covering today and the six previous local days (`›` is disabled on today; titles read `Today`, `Yesterday`, then e.g. `Sat 28 Nov`). On the right: the recency label as the explicit refresh action (`Refreshing…` with an activity indicator while scanning) and the ⚙︎ button.
- **Hero:** eyebrow `ESTIMATED FOCUS`, the day's graded focus (see Work density) in a 34 pt rounded semibold face with tabular digits, followed on the same baseline by `of 8h 25m active` when grading lowered it, then `412,640,118 tokens · ≈ €98.40`. When the day has unpriced tokens, a warning triangle follows with a tooltip and VoiceOver label listing the affected models and pointing to ⚙︎ → Pricing. Days before activity-slice coverage show `—` and the coverage start date.
- **Timeline:** the day's focus blocks on a 06–24 track (00–24 when work started before 06:00), hour marks every three hours (six on the full day), and a `now` marker on today. A block that runs past midnight is clipped to each day. Graded blocks are coloured by work density in the chosen scheme (Aurora: indigo light → teal steady → lime dense), blending over a few minutes where the tier changes, and a legend below lists minutes per tier (`Dense 2h 40m  Steady 50m  Light 4h 55m`). With Track projects on, the majority project shows as a 2 pt strip in its colour under the block and its tooltip names it. Ungraded blocks (before tool calls were counted) keep the old fill: the project colour, or neutral.
- **Stats row:** three divider-separated cells — `TASKS` (tool calls), `LINES` (+added in green, −removed in orange, from git; caption `in 3 repos` or `No commits`), `BLOCKS` (longest block). Until an adapter has ever counted a task or tool call, `TASKS` shows `—` with the caption `Not counted yet` rather than a zero. `LINES` shows `—` with `Git counting off`, `Reading git…` (before the first read) or `Git unavailable` (no Command Line Tools), never a zero it does not know.
- **Projects:** with Track projects off, one quiet row: `Show time per project` and an `Enable` button. On: a `PROJECTS · focus · tokens` list, rows for the day's top three projects (colour swatch, folder name, focus, compact tokens in the selected scope) sorted by focus, one neutral `N other projects` row for the rest, then a neutral `Unattributed` row for focus and tokens without project detail so the rows add up to the hero. A day without detail says `No project detail for this day.` (`Collecting project detail…` while importing). Rows show tokens, not tasks: the adapters do not count tasks yet, so a per-project task count would be a misleading zero. Switching to tasks needs task parsing plus its own project backfill.
- **This week:** seven bars of graded focus per day, filled with the density ramp from dense at the base to light at the top (unselected bars at 55% opacity, the selected one outlined), oldest to today, with single-letter weekdays; the selected day is emphasised and clicking a bar opens that day. Below them, the workload guard's week load line (see Workload guard).
- No footer. Quit lives in the ⚙︎ menu (`⌘Q`).

### ⚙︎ menu

A native `NSMenu` anchored to the ⚙︎ button. It replaces the Settings window.

- **Menu Bar Shows ▸** Focus Time · Tokens · API Equivalent (checkmark on the current choice).
- **Tokens ▸** All tokens · Input tokens · Output tokens (badge shows the current scope).
- **Currency ▸** USD, EUR, JPY, GBP, CNY. A currency without an approved exchange rate stays visible but disabled.
- **Density Colors ▸** Aurora (default) · Ember · Ocean · Graphite, each with a light → dense swatch; the badge shows the current scheme. Display only: choosing one queries nothing.
- **Pricing ▸** the active catalog status (disabled info line), unpriced models when present, and Copy Pricing Update Prompt.
- **Log Folders ▸** per provider: its folder, Choose … Folder…, Revoke … Access (when granted); then Show Local Data in Finder.
- **Workload ▸** Break Reminders ✓ · Evening Wind-Down ✓ · Daily Limit ▸ Auto (8h) / 6–10h · Weekly Limit ▸ 40 / 45 / 48 / 55h · Working Days ▸ (weekday checkmarks, from the locale's first weekday) · Notifications (on by default; disabled outside the app bundle; a disabled hint appears when macOS denied permission).
- **Launch at Login** (checkmark).
- **Track projects** (checkmark; off by default) and **Delete project detail…**, which confirms in a native alert, turns tracking off, securely deletes the detail, and keeps token totals, focus and pricing. With tracking off, detail found at launch (for example from a restored backup) is deleted the same way.
- **Count lines from git** (checkmark; on by default). Off stops every git run and securely deletes the stored repository roots, also at launch when a restored backup brings some back; on marks imported history for a new repository discovery.
- **Share Activity on Discord** (checkmark). The first enable shows a native alert with the exact preview, the Tokenboard mark, and the disclosure; Cancel leaves it off. While enabled, a disabled status line shows the connection state and `Retry Discord` appears for recoverable failures. Disabled with a tooltip in builds without a Discord application ID.
- **Database Recovery…** only when the ledger needs recovery; it opens a small standalone window with Reveal Data, Restore Latest Backup, Retry Preservation and Quit.
- **About Tokenboard** (standard About panel) and **Quit Tokenboard** `⌘Q`.

While a database restore or recovery action is in progress, preference items are disabled.

### Discord Activity

- `Playing Tokenboard`, details `Focused 5h 40m today` (or `Today's AI coding usage` without focus), state `46 tasks · 413M tokens` (or `413M tokens today` without tasks, `No usage yet today` at zero), the `tokenboard` mark asset, and a static **View on GitHub** button.
- Consent version 4. Earlier consent never carries over. Lines from git and repository names or paths are never part of the activity.

## Visual grammar

| Element | Treatment |
| --- | --- |
| Eyebrow | 11 pt semibold uppercase, 0.6 pt tracking, secondary label |
| Primary number | Rounded system face, semibold, tabular digits |
| Secondary value | 13 pt secondary label |
| Separation | System dividers; no cards, no nested boxes |
| Mark | Dial: a ring at 18–35% ink with a three-quarter arc from twelve o'clock clockwise to nine, round caps. Full-colour tile `#F4F3EF` with `#1D1F24` ink for the app icon and Discord. |
| Colour | Meaning only: lines added/removed, selection, project identity, warnings |

System appearance, increased contrast, reduced motion, Dynamic Type behaviour, keyboard focus, and VoiceOver semantics take precedence over a pixel-perfect match. Every timeline, stat cell, and week bar has a combined VoiceOver label (for example `Today, 2 hours 40 minutes estimated focus`).

## Number semantics

- Days are local calendar days.
- Only additive usage contributes to totals. Input combines uncached and unclassified input; cache combines cache reads and every cache-write duration; output counts reasoning once.
- Token scope (All / Input / Output) filters token totals and API-equivalent estimates. Focus, blocks, and the timeline come from activity slices and are the same in every scope.
- One activity slice is one provider-only five-minute bucket containing additive usage; multiple providers in the same slice count once. Slices up to 15 minutes apart form one estimated focus block. The surface says “estimated focus,” never “hours worked” or “productivity.”
- Tasks are human prompts that received at least one billed response; tool calls are tool invocations the model requested. Subagent work counts toward tool calls but never starts a task.
- Lines are lines added and removed in non-merge commits the user authored (author email equal to the repository's effective `user.email`, ignoring case), on every ref except stashes, notes and `refs/original`, in the repositories coding agents worked in during the last 120 days, cut into local days by author date. Binary files, dependency lockfiles and files `.gitattributes` marks `linguist-generated` or `linguist-vendored` are skipped; renames are detected. A commit counts once across refs, worktrees and clones, and a rebased or cherry-picked copy (same author time and per-file counts) once too; a squash merge of commits that also survive on a branch counts twice. Uncommitted work counts once committed. The agent edit counters (`lines_added`, `lines_removed`) are still stored for rollback but no longer shown: they counted a newly written file as all added and an overwrite as nothing removed.
- A billed Claude Code response (`requestId` + `message.id`) counts once, wherever it appears: a copy in a resumed or forked session's log adds no tokens, requests, context, tasks, tool calls, project tokens or activity slice, and the tool results after it add no lines. The first file read keeps it. Codex token counts carry no provider response ID and are not deduplicated across files. Responses older than 60 days are forgotten, so a copy of one would count again.
- History imported before that rule is corrected once, per source, after the agent-activity backfill (`IncrementalScanner.correctBilledResponses`): copies in logs that still exist are subtracted. A copy whose other file is already deleted cannot be detected, and history whose logs are gone is never touched. Tasks, tool calls and lines are subtracted at their quarter hour; usage and request counters imported before quarter-hour storage are taken from the hour (or day) row they were copied into, which keeps hour and day totals exact but may move up to 45 minutes of tokens (or a request within the day) between buckets. A copy whose old placement is ambiguous stays counted. The pass replays the old import with today's parser, whose token mapping has not changed since 2026-08-26, longer ago than Claude Code keeps logs.
- **Work density:** each five-minute step of a focus block, bridged steps included, is graded by the tool calls in its UTC quarter hour — light under 10 (counts 25%), steady 10–39 (60%), dense 40+ (100%) — so a background agent trickling along overnight stays visible but counts for less. Graded focus drives the hero, the week bars, the menu bar value, per-project focus and Discord; raw active time stays in the hero detail and the block tooltips. Steps before the first counted tool call are ungraded and count in full, never as light. The quarter hour in progress is projected from its elapsed part (at least five minutes). Tool calls are the signal because they are stored at real quarter-hour grain and mean the same across models; a quarter hour of pure conversation grades light. The workload guard still uses raw focus. Colours come from the scheme chosen in ⚙︎ → Density Colors (`DensityColorScheme`, light / steady / dense): Aurora dark `#4A5AA8` `#1F9E96` `#A6E05A`, light `#9AA5DF` `#2AA79F` `#3B7410`; Ember dark `#7A3F9C` `#D0507F` `#F5B04E`, light `#BF7FCC` `#C0406F` `#8A4500`; Ocean dark `#36589A` `#4A8FE0` `#A6D1FF`, light `#85A9DE` `#3F75C4` `#173F7A`; Graphite dark `#5E5E63` `#98989E` `#ECECF0`, light `#A6A6AB` `#6E6E73` `#2C2C2E`. Every ramp is validated per appearance for monotone lightness (OKLCH ΔL ≥ 0.06 between steps) and a light end of at least 2:1 on the popover; Ocean and Graphite are one-hue ramps.
- Project focus: each five-minute activity slice of a block goes to the project with the most tokens in that slice's UTC quarter hour (all tokens, whatever the scope); bridged minutes take the block's majority project; slices without project tokens are unattributed. Each step counts at its density weight and minutes are rounded once by largest remainder, so the rows add up to the graded hero. Ties go to more tokens, then the smaller project id. A project's colour is one of six slots picked from a stable hash of its id, so it does not change with rank; two projects of the visible week that prefer the same slot are separated in id order, so a project keeps one colour across the week.
- API-equivalent value is an estimate from the effective-dated local pricing catalog, never a bill. An explicit zero price is known-free; only a missing price is unpriced, and unpriced tokens stay in the token total.

## State behavior

- **Starting / first import:** activity indicator with `Importing usage…` or `Loading usage…`; never a misleading zero.
- **Ready:** the selected day as described above.
- **Ready with zero:** `0m`, `0 tokens`, empty timeline, and `No AI work recorded yet today.` (or `on this day.`).
- **Refresh:** keep the cached day visible while replacing it.
- **Failure:** `Usage unavailable` with the reason and `Try Again`, or `Database Recovery…` when the ledger needs it.

## Implementation map

- `StatusItemController` owns the status item, the transient popover, the ⚙︎ menu commands, the Discord consent alert, and calendar/time-zone change observation.
- `WorkdayPopoverPresentation` turns `AppPublishedState` into the selected day, timeline, stats, and week strip as plain values; `StatusItemPresentation` does the same for the menu bar. Both are pure and unit-tested.
- `WorkdayPopoverView` renders them in SwiftUI; `SettingsMenuButton` anchors the native menu to a real AppKit view.
- `SettingsMenuState` derives the menu's checkmarks, enabled currencies, sources, and Discord status from the model; `SettingsMenuBuilder` builds the `NSMenu` and routes `SettingsMenuCommand`s.
- `TokenboardMark` is the single source of the dial's geometry for the menu bar glyph, the consent preview, and (through the debug-only `--export-mark` command) the app icon and Discord asset.
- `AppModel` queries and caches only the Today and 7D snapshots. After authoritative imports it refreshes immediately; incremental ingestion refreshes at most once a minute while the popover is open and every five minutes while it is closed.
- `ProjectDaySplit` (pure) splits one day's blocks by project from `ProjectUsageSnapshot`, which `AppModel` reads with the same instant and calendar as the week snapshot. The scanner replays opt-in project detail into the v10 quarter-hour tables after each usage scan; see `IncrementalScanner.replayProjectDetail`.
- `WorkPatternCalculator` derives focus blocks (`WorkPatternSnapshot.focusBlocks`), per-day focus, and block counts on demand from activity slices without storing sessions or scores.
- `FSEventWatcher` uses native file events as the fast path, with bounded read-only metadata reconciliation for missed appends. Neither path reads source contents beyond the incremental scan.
- `GitLineService` (core actor) learns repositories from the working directories the scanner sees (Claude `cwd`, Codex `session_meta` / `turn_context`), resolving each once per process with `git rev-parse --show-toplevel --git-common-dir` so worktrees fold into their main checkout, and stores roots in the v14 `repository_roots` table. Imported history is searched once per source by the resumable `.repositoryDiscovery` batch (only up to the usage checkpoint, skipping logs last written before the 120-day window). `GitLineCounter` runs `/usr/bin/git` without a shell, in its own process group (10 s timeout, 32 MiB output cap, no pager, prompts, optional locks, transports, implicit bare repositories, external diff, textconv, signatures or fsmonitor) and never runs it while `xcode-select -p` fails. `GitLineSnapshot` keeps raw commits so any day and zone is cut without re-running git. `AppModel` reads after a history refresh at most every five minutes, at once on a day or zone change, and when the popover opens with data older than a minute; a failed repository keeps its last good commits. One read of a synthetic 5,000-commit repository (128 commits in the window) takes about 0.12 s; seven days are tallied in under a millisecond.
- `DiscordPresenceCoordinator` owns opt-in state and serializes lifecycle reconciliation; `DiscordIPCClient` implements Discord's framed same-user Unix-socket protocol and serializes only the allowlisted fields.

## Workload guard

Prevents overwork without scores or streaks. Limits come from research; what is normal is learned from the user's own history. Everything is computed on-device from the activity slices already stored.

- **Workdays.** The guard counts workdays from 04:00 to 04:00 in the viewing zone, so work after midnight belongs to the evening before it (a finish at 00:30 reads as 24:30). Every guard measure, the work-day run, rest days, the week load and "Done for today" use workdays; the popover's hero, timeline and work patterns stay on calendar days.
- **Measures.** Estimated focus is the workday's share of focus blocks (blocks the popover cuts at midnight are joined). A *continuous block* runs until an idle gap of 10 minutes or more (a real break). *Work span* is first to last activity minus idle gaps of 60 minutes or more. *Finish* is the last activity.
- **Baselines** use the last 28 work days (days with at least 30 minutes of estimated focus) within the last 120 workdays, never today: typical band = 25th–75th percentile of focus; heavy = median + 2 × 1.4826 × MAD; usual finish = 75th percentile; break rhythm = median focus-block length clamped to 50–90 minutes (60 until five blocks exist); usual week = median of the last four complete weeks. Days before activity coverage are unknown, not light. Until 10 work days exist the meter reads `Learning your rhythm · n of 10 days` and only research limits apply.
- **Research limits** (never relaxed automatically): break after the rhythm (HSE: 5–10 minutes after 50–60 minutes of screen work; micro-breaks raise vigour and lower fatigue, Albulescu et al. 2022); daily work span 8h (Auto); weekly 48h, where output stops rising with hours (Pencavel), with a fixed warning at 55h (WHO/ILO, Pega et al. 2021); a rest day after 7 work days in a row, or when every non-working day this week was worked (Pencavel); late = 60 minutes past the usual finish or after 22:00 (at the 22:00 cap the copy says "past 22:00" rather than citing a later usual finish), since detachment after work aids recovery (Wendsche & Lohmann-Haislah 2017). A long day past the daily limit uses the late nudge's slot and action.
- **One nudge** at most, by priority: week / rest day → late / long day → break. Actions: Snooze 30m (break), Done for today (mutes every nudge for the work day), Plan a day off (dismisses the week nudge's current concerns until the locale's week ends; crossing 55h or losing the rest day afterwards brings it back). Snoozing one kind on three consecutive workdays raises its personal threshold 10% once the baseline is learned, never past the research limit; a snoozed break rises at most to 60 minutes (HSE) unless the personal rhythm is longer. The nudge shows only on Today.
- **Surfaces.** Pace meter under the hero (band, fill, orange daily-limit tick; `Within / Above your typical day`, `Heavy day for you`, `Lighter than usual`); the nudge banner (orange tint) or the quiet `25m in this block · break suggested at 1h 5m (your rhythm)` line; `This week 31h 20m · no rest day` with the usual-week tick and the orange limit tick. Orange marks only past-a-limit or above-typical.
- **Notifications** are on by default; the first launch with them on asks macOS once, and a refusal shows in the Workload menu. Each reminder has one button matching its banner (Snooze 30 min, Done for today, Plan a day off), and clicking it opens the popover. Each kind is decided on its own (a higher nudge never holds back a lower one) and fires at most once per workday (a break once per block), never while the screen is locked (initial state from `CGSessionCopyCurrentDictionary`, then `com.apple.screenIsLocked` / `…Unlocked`), and macOS applies Focus. Evaluation runs with each snapshot refresh plus one one-shot timer, armed only while a block is in progress, at the next moment the outcome can change (break due, block ending, late threshold, snooze end; at least 30 s away). No timer runs while idle. With the popover closed, snapshots refresh at most every five minutes while logs grow, so a reminder arrives at its due time when the data is fresh and at most about five minutes late otherwise (one minute with the popover open).
- **Implementation.** `WorkloadGuard` (core) is pure over history, settings, state, `now` and one calendar; `UsageQueryService.workloadHistory` reads 120 local days in one bounded query (≈72 ms release, 23k slices, on a dense synthetic year). `WorkloadGuardController` owns preferences, the timer and notifications; `WorkloadPresentation` and `WorkloadViews` render it.

Sources: HSE, *Display screen equipment (DSE) workstation FAQ — breaks*; Albulescu P. et al. (2022) "Give me a break!" micro-breaks meta-analysis, *PLOS ONE* 17(8): e0272460; Pencavel J. (2014) *The Productivity of Working Hours*, IZA DP No. 8129; Pega F. et al. (2021) WHO/ILO joint estimates of heart disease and stroke from long working hours, *Environment International* 154: 106595; Wendsche J. & Lohmann-Haislah A. (2017) A meta-analysis on antecedents and outcomes of detachment from work, *Frontiers in Psychology* 7: 2072.

## Guardrails

- Do not add remote network access, telemetry, accounts, or cloud sync. Discord support is limited to the documented same-user local IPC socket.
- Do not add windows for preferences; durable preferences belong in the ⚙︎ menu.
- Do not add decorative cards, gradients, animation, mascots, or accent colours without semantic purpose.
- Do not hide scope, pricing coverage, loading, empty, or failure states for visual cleanliness.
- Do not add streaks, rewards, scores, or rankings.
