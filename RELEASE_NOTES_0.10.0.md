# Tokenboard 0.10.0

Tokenboard 0.10.0 turns the app into one read of your working day with Claude Code and Codex. A single popover shows today or any of the six days before it: estimated focus graded by work density, the day's timeline, tasks, lines from your own git commits, exact tokens and their API-equivalent cost. It adds Insights, a workload guard, notifications and an optional per-project split.

## Breaking changes

- The History window, the Settings window and the companions are gone. Every preference now lives in the popover's ⚙︎ menu, and the popover covers the last seven days.
- Discord Activity now shares today's focus, task count and token total with the Tokenboard mark. Because the shared content changed, Tokenboard asks for your consent again before it shares anything.

## What's new

- **Work density.** Focus is graded by the tool calls in each quarter hour against your own typical pace (the median of your working quarter hours over the previous 28 days), in five levels from trickle to peak. Background sessions trickling along at night no longer inflate your day. The timeline and the week bars are coloured by level, with four colour schemes in ⚙︎ → Density Colors.
- **Insights.** The last seven days against your typical: tokens per hour, lines per million tokens, prompts per hour, tool calls per prompt, deep stretches of 90 minutes or more and your peak hours. When something is unusual, one line under the hero says so.
- **Workload guard.** Break, long-day, late-evening, weekly-hours and rest-day reminders, learned from your own rhythm and capped by research-based limits. At most one nudge at a time, with Snooze 30m, Done for today and Plan a day off. No streaks or scores.
- **Notifications.** A log folder that stops being read, a new model without a price, last week's unusual insight, and an optional API-equivalent threshold for the day.
- **Lines from git.** The LINES cell counts lines added and removed in your own commits in the repositories your agents worked in. It runs Apple's `/usr/bin/git` read-only, with every network transport disabled; turn it off in the ⚙︎ menu to stop git and securely delete the stored repository paths.
- **Projects (opt-in).** Focus and tokens for the day's top three projects, from the folder name of the agent's working directory. Off by default; ⚙︎ → Delete project detail… turns it off and securely deletes what was stored.
- **Tasks and tool calls** for Claude Code and Codex, including subagent work.

## Fixes and accuracy

- A billed Claude Code response is counted once even when a resumed or forked session copies it into another log, and copies already in your history are corrected once.
- Usage is stored per UTC quarter hour, so days and hours always follow the time zone your Mac is in now, including after travel and across daylight-saving changes.
- Messages Claude Code injects (background-task notices, messages from other sessions) no longer count as typed prompts.
- Agent worktrees count as the repository they belong to.
- Codex updates that carry only rate limits are no longer counted as malformed records.
- Pricing adds Claude Sonnet 5.5, Haiku 5.5, Fable and Mythos 5.2, GPT-6.1, GPT-6.2 and GPT-6.3 Astra, and refreshes ECB exchange rates to 14 December 2026.

## Upgrading

Your 0.9.x database upgrades in place, after an automatic backup. Token totals, prices and activity history are kept. Homebrew users run `brew upgrade --cask tokenboard`; remove quarantine from the upgraded app again, as on first install.

## Agent-owned acceptance record

- Performer: Claude Code coding agent (Claude Opus 5.6)
- Date: 2026-12-22
- Tested source commit: `dc91e3cea37539745f02ba05c85c2ef805ca92e2`, in clean clones without uncommitted files.
- Isolation: a separately identified, ad-hoc-signed copy of the release app (`com.tokenboard.Tokenboard.ResourceGate.*`) with a private Application Support directory and empty inputs. Release acceptance did not access real source logs, the real Tokenboard ledger, or a real Discord account.
- Automated suite: 788 tests, 10 opt-in snapshot and benchmark tests skipped, 0 failures. This covers synthetic incremental import, deletion retention, upgrades from every prior schema, Discord payloads and local IPC, clear-on-disable, unavailable and Retry. A first run from a folder under the `/tmp` symlink failed on path comparisons in the tests; the same commit passed from an ordinary path.
- Synthetic 5,100-file import benchmark: 4.21 seconds; 40,583,168 bytes maximum RSS. Passed the unchanged 10-second and 512-MiB limits.
- Five-minute native idle gate: 0.008% average and 2.0% maximum sampled CPU; 100,384 KiB peak RSS; 12,992 KiB RSS growth; 42 file descriptors; 5 threads; no child process; no network socket; prompt shutdown. Passed all unchanged limits.
- Release bundle: version 0.10.0 (build 21), universal arm64/x86_64, valid signature, expected unsandboxed local-IPC entitlement boundary. Archive checksum and all 59 bundled pricing models verified.
- Tooling contracts and patch whitespace checks passed.
- GitHub Actions independently passed the standard CI gate for the tested source commit ([run 51184393730](https://github.com/Typiqally/tokenboard/actions/runs/51184393730)).
- Acceptance logs are retained in `.build/artifacts/0.10.0-acceptance/` in the release workspace.

The temporary acceptance app, private data and isolated preference file were removed automatically after verification. The `v0.10.0` tag points at the tested source commit itself.

**Full changelog:** https://github.com/Typiqally/tokenboard/compare/v0.9.5...v0.10.0
