# Tokenboard 0.11.0

Tokenboard 0.11.0 opens on the answer: how your day went, with one row per topic that leads to its own page. It counts thirteen more coding agents, shows which models did the work, and can keep model prices current by itself once you allow it.

## Tokenboard can now go online, if you allow it

Until now Tokenboard never made a network request. It can now read two public files from its own GitHub repository about once a day: the model price list and the newest version number.

- **It asks first.** The first time you open the popover after upgrading, choose Allow or Stay Offline. Nothing is requested before you do.
- **Nothing about you is sent:** no usage data, identifier, cookie or app version. GitHub sees your IP address, as with any website.
- **New versions are only announced.** Tokenboard never downloads or installs them.
- **Your own prices stay.** The newer list decides a price both have; models and earlier periods only yours has are kept.
- Each check has its own switch in ⚙︎ → Online Checks. The details are in [PRIVACY.md](https://github.com/Typiqally/tokenboard/blob/main/PRIVACY.md#online-checks).

## What's new

- **A calmer popover.** The front page shows your focus, the day and a nudge when there is one, then a row each for Usage, Projects, Output and This week. Each row opens its own page; clicking the timeline opens Pace.
- **The day as a ridge.** The denser the work, the higher the timeline climbs.
- **A menu bar dial that fills** with today's focus and closes at your daily limit (8 hours unless you changed it).
- **Models.** The Usage page shows which models did the day's work, with each one's share, tokens and API-equivalent cost.
- **Thirteen more coding agents:** Gemini CLI, Pi, Qwen Code, Kimi Code, Kimi CLI, GitHub Copilot CLI, OpenClaw, Grok Build, OpenCode, Kilo, Goose, ZCode and Cline. Choose the folder of each one you use; none is required, Claude Code and Codex included. They are built from each tool's published source and tested on synthetic logs only, so compare their first totals with the tool's own. The [README](https://github.com/Typiqally/tokenboard#which-coding-agents-does-tokenboard-support) lists what each one can count.
- **Prices** for Claude Opus 5.6 and Sonnet 5.6, and ECB exchange rates of 22 December 2026.
- **New version notifications**, once per version, with their own switch.

## Fixes

- A clock set back to before Tokenboard began tracking no longer stops the app.
- A log folder that cannot be read stays in the Log Folders list its alert points to.
- Tokenboard no longer counts every skipped record again after each log write, which cost time with a long history.
- While connected, Discord sharing no longer holds one of the few threads the rest of the app works with.

## Upgrading

The database format is the same as in 0.10.0, so your history stays as it is. Homebrew users run `brew upgrade --cask tokenboard`; remove quarantine from the upgraded app again, as on first install.

## Agent-owned acceptance record

- Performer: Claude Code coding agent (Claude Opus 5.6)
- Date: 2026-12-30
- Tested source commit: `71885cd99faf4699a660d93998e472177b8a254f`, in a separate worktree without uncommitted files.
- Isolation: separately identified, ad-hoc-signed copies of the release app (`com.tokenboard.Tokenboard.ResourceGate.*` and `.LiveCheck.*`) with private Application Support directories and empty or synthetic inputs. Release acceptance did not access real source logs, the real Tokenboard ledger, or a real Discord account.
- Automated suite: 973 tests, 13 opt-in snapshot and benchmark tests skipped, 0 failures. This covers synthetic incremental import, deletion retention, upgrades from every prior schema, Discord payloads and local IPC, clear-on-disable, unavailable and Retry.
- Synthetic 5,100-file import benchmark: 5.98 seconds of processor time, 9.66 seconds elapsed on a busy machine; 41,009,152 bytes maximum RSS. Passed the 8-second processor time and 512-MiB limits.
- Five-minute native idle gate: 0.009% average and 2.1% maximum sampled CPU; 90,528 KiB peak RSS; 35,297 KiB peak footprint; 192 KiB footprint growth; 44 file descriptors; 5 threads; no child process; no network socket; prompt shutdown.
- The idle gate changed during this acceptance. It first failed twice, with 40,928 and 70,560 KiB of RSS growth, on a Mac short of memory. Readings every five seconds showed resident memory falling from 108,720 to about 36,000 KiB while the footprint stayed between 32 and 36 MB: macOS had taken memory back from an idle app, and the gate counted that as growth. It now measures how far the footprint rises, with the same 32-MiB limit.
- Online checks: an isolated copy with the notice answered read the published price list and newest version from GitHub, kept a synthetic model of its own, and left no socket open. A fresh copy with the notice unanswered opened none.
- Release bundle: version 0.11.0 (build 22), universal arm64/x86_64, valid signature, expected unsandboxed local-IPC entitlement boundary.
- Tooling contracts and patch whitespace checks passed.
- The online checks had a security and a correctness review, and the popover redesign a correctness review. Findings that affected users' data, privacy or shown values were fixed before release.
- GitHub Actions independently passed the standard CI gate on macOS and Linux for the tested source commit ([run 52760540561](https://github.com/Typiqally/tokenboard/actions/runs/52760540561)).
- Acceptance logs are retained in `.build/artifacts/0.11.0-acceptance/` in the release workspace.

The temporary acceptance apps, private data and isolated preference files were removed after verification. The `v0.11.0` tag points at the tested source commit itself.

**Full changelog:** https://github.com/Typiqally/tokenboard/compare/v0.10.0...v0.11.0
