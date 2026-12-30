# Tokenboard 0.12.0

Tokenboard 0.12.0 lets you choose what the popover leads with, fills the Discord logo with your day, and counts lines again in repositories with thousands of commits.

## What's new

- **Choose the headline.** ⚙︎ → Headline picks the large number on the front page: focus or tokens. With tokens on top, the focus moves to the line below. What the menu bar shows stays a separate choice.
- **The Discord logo fills with your day.** If you share your activity on Discord, the ring now grows with every quarter hour of focus and closes at eight hours. The scale is always eight hours, not your own limit, so the image says nothing that the focus time beside it does not. Discord sharing is still off until you turn it on.
- **A shorter first run.** Tokenboard lists the coding agents it finds on your Mac, switched on, and starts with one button, Show My Day. Until you press it, it only checks which folders exist.

## Fixes

- Lines from git appear again for repositories with thousands of your commits. Tokenboard used to count them all again each time and gave up after 10 seconds; now it counts only the new ones.
- A repository whose folder is gone is skipped, instead of failing every five minutes.
- Tokenboard waits up to five seconds when another program holds its database.
- VoiceOver no longer reads "This week" twice, and a fresh update is no longer "in 0 seconds" old.

## Upgrading

The database format is the same as in 0.11.0, so your history stays as it is. Homebrew users run `brew upgrade --cask tokenboard`; remove quarantine from the upgraded app again, as on first install.

## Agent-owned acceptance record

- Performer: Claude Code coding agent (Claude Opus 5.6)
- Date: 2026-12-30
- Tested source commit: `bbfecf163cc0b41a9ed056da195f64da46c8eda4`, in a separate worktree without uncommitted files.
- Isolation: a separately identified, ad-hoc-signed copy of the release app (`com.tokenboard.Tokenboard.ResourceGate.*`) with a private Application Support directory and empty inputs. Release acceptance did not access real source logs, the real Tokenboard ledger, or a real Discord account.
- Automated suite: 1,015 tests, 13 of them skipped as opt-in, 0 failures. This covers synthetic incremental import, deletion retention, upgrades from every prior schema, Discord payloads and local IPC, clear-on-disable, unavailable and Retry.
- Synthetic 5,100-file import benchmark: 4.45 seconds of processor time, 6.25 seconds elapsed; 40,960,000 bytes maximum RSS. Passed the 8-second processor time and 512-MiB limits.
- Five-minute native idle gate: 0.007% average and 0.7% maximum sampled CPU; 103,024 KiB peak RSS; 31,617 KiB peak footprint; 2,096 KiB footprint growth; 42 file descriptors; 5 threads; no child process; no network socket; prompt shutdown.
- Release bundle: version 0.12.0 (build 23), universal arm64/x86_64, valid signature, expected unsandboxed local-IPC entitlement boundary.
- Tooling contracts and patch whitespace checks passed.
- Discord images: the application's public asset list holds all 33 dial images and the still `tokenboard` mark that earlier versions send. The filling logo was not tried on a real Discord profile.
- GitHub Actions independently passed the standard CI gate on macOS and Linux for the tested source commit ([run 52791338347](https://github.com/Typiqally/tokenboard/actions/runs/52791338347)). Its two macOS jobs passed on the second attempt; in the first, GitHub had no Mac to run them on.
- Acceptance logs are retained in `.build/artifacts/0.12.0-acceptance/` in the release workspace.

The `v0.12.0` tag points at the tested source commit itself.

**Full changelog:** https://github.com/Typiqally/tokenboard/compare/v0.11.0...v0.12.0
