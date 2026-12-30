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
