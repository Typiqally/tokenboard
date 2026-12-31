<p align="center">
  <img src="Resources/AppIcon.png" width="104" height="104" alt="Tokenboard app icon: a plain dial with a three-quarter arc">
</p>

<h1 align="center">Tokenboard</h1>

<p align="center"><strong>See how your working day with Claude Code, Codex and other coding agents went, from the macOS menu bar. Linux and Windows are in beta.</strong></p>

<p align="center">
  Estimated focus time, work density, tasks, committed lines, exact token usage and API-equivalent cost.<br>
  Read locally from your agents' own logs. No account, no cloud, no telemetry.
</p>

<p align="center">
  <a href="https://github.com/Typiqally/tokenboard/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Typiqally/tokenboard?display_name=tag&sort=semver"></a>
  <a href="https://github.com/Typiqally/tokenboard/actions/workflows/ci.yml"><img alt="CI status" src="https://github.com/Typiqally/tokenboard/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="macOS 14 or newer" src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple">
  <img alt="Linux and Windows in beta" src="https://img.shields.io/badge/Linux_and_Windows-beta-black">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white">
  <img alt="Local-only data" src="https://img.shields.io/badge/data-local_only-2F855A">
</p>

<p align="center">
  <a href="#install">Install</a> |
  <a href="#what-does-tokenboard-show">Features</a> |
  <a href="#faq">FAQ</a> |
  <a href="PRIVACY.md">Privacy</a> |
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<table align="center"><tr>
<td><picture><source media="(prefers-color-scheme: light)" srcset="docs/design/popover-today-light.png"><img src="docs/design/popover-today-dark.png" width="350" alt="Tokenboard's popover for today with synthetic data: 5h 36m estimated focus of 6h 30m active, a timeline where two focus blocks rise like ridges, higher and brighter where work was denser, a break suggested in 53 minutes, and four rows: usage of 312M tokens worth about $76.80 at API prices, the leading project, 38 tasks with +1.36K and −508 lines, and a week of 15h 40m."></picture></td>
<td><picture><source media="(prefers-color-scheme: light)" srcset="docs/design/popover-week-light.png"><img src="docs/design/popover-week-dark.png" width="350" alt="Tokenboard's This week page with synthetic data: 15h 40m of work against a usual 34 hours and a 48 hour limit, a bar per day, and insights against the user's typical week, such as 14 deep stretches up 40% and peak hours 13 to 17."></picture></td>
</tr></table>

**Tokenboard is a free, open-source menu bar app for developers who work with AI coding agents.** It is made for macOS, with [beta versions for Linux and Windows](#linux-beta). It reads the local logs that [Claude Code](https://github.com/anthropics/claude-code), [OpenAI Codex](https://github.com/openai/codex) and [thirteen other coding agents](#which-coding-agents-does-tokenboard-support) already write, and turns them into one honest read of your day: how long you were in focus with an agent, how dense that work was, how many tasks and tool calls it took, how many lines you committed, how many tokens it used and what those tokens would cost at public API prices. Your usage data stays on your computer.

## Latest release

**Tokenboard 0.12.0** (December 2026) lets you choose what the popover leads with, fills the Discord logo with your day, finds your coding agents on the first run, and counts lines in repositories with thousands of commits. Read the [release notes](https://github.com/Typiqally/tokenboard/releases/tag/v0.12.0).

## Install

| System | Needs | Get it with |
| --- | --- | --- |
| macOS | macOS 14 Sonoma or newer, Apple silicon or Intel | [Homebrew](#homebrew) or a [download](#direct-download-for-macos) |
| Linux, beta | Ubuntu 24.04, Debian 13, Fedora 40 or newer, x64 or Arm | [A `.deb` or `.tar.gz`](#linux-beta) |
| Windows, beta | Windows 10 version 1809 or newer, or Windows 11 | [An installer](#windows-beta) |

### Homebrew

```zsh
brew install --cask typiqally/tokenboard/tokenboard
xattr -dr com.apple.quarantine /Applications/Tokenboard.app
open /Applications/Tokenboard.app
```

Tokenboard is ad-hoc signed and not Apple-notarized yet. Homebrew verifies the download; the second command removes quarantine from the installed app only. Upgrade with `brew upgrade --cask tokenboard`, uninstall with `brew uninstall --cask tokenboard`.

### Direct download for macOS

Download `Tokenboard-<version>.zip` from the [latest GitHub release](https://github.com/Typiqally/tokenboard/releases/latest) and check it against the SHA-256 digest GitHub publishes for the asset before you open it.

### Linux (beta)

Releases after 0.12.0 include the Linux app. Download the file for your computer from the [latest GitHub release](https://github.com/Typiqally/tokenboard/releases/latest): `amd64` for most, `arm64` for Arm.

On Ubuntu and Debian, in the folder you downloaded it to:

```bash
sudo apt install ./tokenboard_*.deb
```

On other distributions, install GTK 4.14 or newer if it is missing and unpack the `.tar.gz` into your home folder:

```bash
mkdir -p ~/.local && tar -xzf tokenboard-*-linux-*.tar.gz -C ~/.local
```

Then open Tokenboard from your app launcher. If it is not there after unpacking, sign out and in once. To update, install or unpack the newer version the same way and start Tokenboard again. `sudo apt remove tokenboard` removes the package and keeps your history.

Tokenboard shows its dial in the tray of KDE, Xfce and others, and on Ubuntu. GNOME elsewhere shows no tray without its AppIndicator extension; open Tokenboard from the launcher there. The window has everything.

### Windows (beta)

Releases after 0.12.0 include the Windows app. Download `Tokenboard-<version>-windows-x64-setup.exe` from the [latest GitHub release](https://github.com/Typiqally/tokenboard/releases/latest) and run it. It installs for you alone and asks for no administrator. Computers with an Arm processor need Windows 11.

The installer is not signed yet, so Windows warns that it does not know the publisher. Compare the file with the SHA-256 digest GitHub publishes for it first:

```powershell
Get-FileHash .\Tokenboard-*-windows-x64-setup.exe
```

If they match, choose More info → Run anyway. Tokenboard then sits beside the clock, at first behind the arrow; drag it out to keep it in sight. To update, run the newer installer. Remove it in Windows' Settings → Apps; your history stays.

### What beta means

The Linux and Windows apps count the same way as the Mac app, with the same code, and show the same day. Every change is tested on Ubuntu 24.04, Windows 11 and Windows Server 2022, but on virtual machines only: not yet on ordinary computers, with a graphics card or a second screen. Please [report what looks off](https://github.com/Typiqally/tokenboard/issues).

### First run

Tokenboard lists the coding agents it finds on your computer, for example Claude Code in `~/.claude/projects` and Codex in `~/.codex/sessions`, all switched on. Switch off what you don't want read, add a folder that is somewhere else, and press Show My Day. Until then it only checks which folders exist; after that it reads the history already there and nothing outside those folders. Add or revoke folders later from ⚙︎ → Log Folders; see [which tools it supports](#which-coding-agents-does-tokenboard-support).

<details>
<summary>Ask a coding agent to install it on a Mac</summary>

```text
Install the latest public release of Tokenboard from
https://github.com/Typiqally/tokenboard.

Prefer the official Homebrew cask typiqally/tokenboard/tokenboard. If Homebrew
is unavailable, download Tokenboard-<version>.zip from the latest GitHub release,
verify its SHA-256 against the digest GitHub publishes for that release asset,
and place Tokenboard.app in /Applications. Do not build from source. If
Tokenboard is already installed through Homebrew, upgrade it instead of deleting
it manually.

Tokenboard is not Apple-notarized. Remove the quarantine attribute only from
the exact installed path /Applications/Tokenboard.app, then open the app and
confirm the installed version. Do not press Show My Day for me.

When it opens, tell me to check the list of coding agents it found, switch off
any I don't want read, and look at the switch for online checks there.
Explain that a model without a known price stays unpriced until the price list
has it, or until I use the ⚙︎ menu > Pricing > Copy Pricing Update Prompt and
give that prompt to an agent. Never invent or guess model prices.
```

</details>

## What does Tokenboard show?

**The menu bar** shows the Tokenboard dial and one number: today's estimated focus (the default), today's tokens, or today's API-equivalent cost.

**One click opens a single day** — today or any of the six before it, with `‹ ›` or the week strip:

| Section | What it tells you |
| --- | --- |
| **Estimated focus** | Focus time for the day, graded by work density. |
| **Timeline** | Your focus blocks from morning to midnight as ridges that climb and change colour from trickle to peak, with a "now" marker. Click it for **Pace**: time at each level, your day against your typical one, and your longest block. |
| **Usage** | Tokens and their API-equivalent cost. Click for the exact count and the split per model. |
| **Projects** (opt-in) | The project that took most of your focus. Click for the day's top three with their tokens. |
| **Output** | Prompts that got a response, and lines added and removed in your own git commits. Click for tool calls and repositories. |
| **This week** | Your week's load. Click for each day, your usual week and limit, and **Insights**: the last seven days against your typical, from tokens per hour to deep stretches and peak hours. |

The ring in the menu bar fills up with your day: it is full when today's focus reaches your daily limit (8 hours unless you change it in ⚙︎ → Workload).

**The ⚙︎ menu** holds every preference: what the menu bar shows, whether the popover leads with focus or tokens, token scope (All / Input / Output), currency (USD, EUR, JPY, GBP, CNY), density colours, pricing, online checks, log folders, workload limits, notifications, launch at login, project tracking, git line counting and Discord.

## How is focus time estimated?

Tokenboard records a five-minute activity slice whenever an agent bills tokens. Slices up to 15 minutes apart form one focus block; a longer gap starts the next. One isolated interaction counts as five minutes.

Each step of a block is then graded by **work density**: the tool calls in its quarter hour compared with your own typical pace, the median of your working quarter hours over the previous 28 days. Five levels — trickle, light, steady, dense, peak — weigh how much of that time counts, so an agent trickling along overnight no longer inflates your day. Until you have seven days of history, a fixed default stands in, and the popover says so.

Focus is an estimate of AI-assisted work, not time tracking. Work without a coding agent is not measured, and Tokenboard never turns it into a productivity score.

## How are tokens and cost counted?

Token totals are exact sums of what the logs record, split into input (including cache reads and writes) and output. A billed response counts once even when a resumed or forked session copies it into another log (Codex is the exception, see [Known limits](#known-limits)).

The **API-equivalent cost** is what those tokens would cost at standard public API list prices. It is not your bill: it cannot reflect subscriptions, discounts, credits or batch pricing. A model is priced at its maker's list price whichever tool ran it. Prices are effective-dated, so old usage keeps the price of its day; a model without a known price stays visibly unpriced instead of being guessed.

Prices stay current by themselves: once you allow it, Tokenboard reads the [price list in this repository](Resources/tokenboard-pricing.json) about once a day, checks it completely and applies it in one step. If you had prices researched yourself, the newer list decides a price both have, and models only yours has are kept. You can turn this off in ⚙︎ → Online Checks. To price a model before the list has it, ⚙︎ → Pricing → Copy Pricing Update Prompt gives you a constrained prompt for Claude Code or Codex; the agent researches official first-party sources and writes a local candidate, which Tokenboard validates and applies in one step while keeping the full price history.

## Workload reminders and notifications

A built-in workload guard learns your rhythm from your own history and checks it against research-based limits: a break after 50–90 minutes of continuous work, an 8-hour daily span, a 48-hour week with a fixed warning at 55 hours, and a rest day after seven working days in a row. It shows at most one nudge at a time — snooze it, call it a day, or plan a day off — with no streaks or scores. The sources are listed in [DESIGN.md](DESIGN.md#workload-guard).

Optional notifications tell you when a log folder stops being read, when a new model has no price yet, when last week had something unusual, when today's API-equivalent cost passes a threshold you set, and when a new version of Tokenboard is out.

## Is Tokenboard private?

Yes. Tokenboard is one native process with no account, cloud service, analytics or telemetry. It sends nothing about you or your usage. It goes online for [two small downloads](#does-tokenboard-go-online) only, once you allow it.

```text
Folders you choose
      ↓ read-only
Local parsers
      ↓ token and activity aggregates per quarter hour
Local SQLite ledger  ←  your own commit counts from local git
      ↓
Menu bar and popover
```

- It stores token and activity aggregates, model IDs, price history and your preferences. It does **not** store prompts, responses, tool output or session IDs, and never edits or deletes your agents' logs.
- **Lines from git** (on by default) stores the full local paths of the repositories your agents worked in, and runs git there, read-only and with every network transport disabled. Turn it off in the ⚙︎ menu to stop git and securely delete those paths.
- **Track projects** (off by default) stores a project's folder name and a salted hash of its path, never the full path.
- **Discord Activity** (off by default) shares only a short daily summary, after an exact preview and your confirmation. See below.

Read the full [privacy and retention model](PRIVACY.md), with what differs on Linux and Windows, including source revocation, local-data deletion and recovery backups.

## Discord Activity

When you turn it on from the ⚙︎ menu, Tokenboard shows on your Discord profile as `Playing Tokenboard` with today's focus, task count and token total, the Tokenboard dial filling up with your focus (full at eight hours) and a **View on GitHub** button. It never sends provider, model, project, path, conversation, cost, timestamps, git data or secrets, and it talks only to the Discord desktop app on your own Mac through its local socket.

## FAQ

### Which coding agents does Tokenboard support?

These, combined into one day, subagent sessions included:

| Tool | Folder to choose | Good to know |
| --- | --- | --- |
| Claude Code | `~/.claude/projects` | |
| OpenAI Codex | `~/.codex/sessions` | Sessions you archived before the first import are not counted |
| Gemini CLI | `~/.gemini/tmp` | No project split: its logs name no folder |
| Pi | `~/.pi/agent/sessions` | |
| Qwen Code | `~/.qwen/projects` | Subagent usage names no model, so it has no price |
| Kimi Code | `~/.kimi-code/sessions` | |
| Kimi CLI | `~/.kimi/sessions` | Its logs name no model, so tokens count without a price |
| GitHub Copilot CLI | `~/.copilot/session-state` | From about version 1.0.93 (October 2026); older logs hold no exact counts |
| OpenClaw | `~/.openclaw/agents` | Versions before 2026.8.1, which moved sessions to a database |
| Grok Build | `~/.grok/sessions` | Usage is logged per turn; no project split |
| OpenCode | `~/.local/share/opencode` | Versions 1.2 and later, version 2 included. Session titles are not counted, and turns run through Claude Code count as Claude Code |
| Kilo | `~/.local/share/kilo` | The CLI and current extension; the older extension's own task files name no model and are not counted |
| Goose | `~/.local/share/goose/sessions` | From version 1.42; older sessions hold only a running total |
| ZCode | `~/.zcode/cli/db` | |
| Cline | `~/.cline/data/sessions` | Since September 2026 Cline leaves separately reported reasoning tokens out of its files, so output can read low. For the extension before version 4, choose its `tasks` folder instead |

Claude Code and Codex are checked against real logs. The others are new in 0.11.0. They are built from each tool's published source and tested on synthetic logs only, so compare their first totals with the tool's own and [report what looks off](https://github.com/Typiqally/tokenboard/issues).

Claude cache writes made through a tool that logs them as one number (Copilot CLI and the last five in the table) have no price, because their price depends on a lifetime the log leaves out.

Tokenboard cannot count tools that keep no exact count per response on your Mac: Cursor, Warp, Devin, Codebuff, Hermes and Factory Droid (running totals only), Amp (new threads are kept on its servers), OpenClaw from 2026.8.1 (compressed records) and Roo Code (no model, and an input count whose meaning changed).

### Does it need an API key or send my data anywhere?

No. It reads files that are already on your Mac and never uploads them or anything taken from them. If you turn on Discord sharing, it hands the [summary described above](#discord-activity) to the Discord app on your Mac.

### Does Tokenboard go online?

Version 0.10.0 and earlier never do. From 0.11.0, Tokenboard asks once and then, if you allow it, reads two public files from GitHub about once a day:

| What | Where | Why |
| --- | --- | --- |
| Model price list | [`Resources/tokenboard-pricing.json`](Resources/tokenboard-pricing.json) on `raw.githubusercontent.com` | New models and price changes appear without updating the app |
| Newest version number | This repository's latest release on `api.github.com` | To tell you a new version is out; it is never downloaded or installed for you |

The requests carry no usage data, identifier, cookie or app version. GitHub sees your IP address and the name `Tokenboard`, as any website sees who visits it. Nothing is requested before you choose, and each check has its own switch in ⚙︎ → Online Checks. With both off, Tokenboard stays offline.

### Is the cost Tokenboard shows what I actually pay?

No. It is an API-equivalent estimate at public list prices — useful for comparing days and seeing what heavy agent use is worth, not a bill. If you are on a Claude or ChatGPT subscription, your real spend is the subscription price.

### How do I see how many tokens I used in Claude Code or Codex today?

Install Tokenboard, choose your `~/.claude/projects` and `~/.codex/sessions` folders, and set ⚙︎ → Menu Bar Shows → Tokens. The menu bar then shows today's exact total, and the popover splits it by day with its API-equivalent cost. Switch ⚙︎ → Tokens to Input or Output to count only one side.

### How much would my Claude Code usage cost at API prices?

Set ⚙︎ → Menu Bar Shows → API Equivalent. Tokenboard prices each model's input, cache and output tokens at the public list price that applied on that day, in USD, EUR, JPY, GBP or CNY, and lists any model it has no price for instead of guessing.

### How do I track how much time I spend working with AI coding agents?

Tokenboard estimates it from when your agents were active: five-minute slices joined into focus blocks, graded by how much work happened in them. The menu bar shows today's focus by default, and the popover shows the day's timeline and the last seven days. See [How is focus time estimated?](#how-is-focus-time-estimated)

### How is Tokenboard different from other Claude Code usage trackers?

Most trackers answer "how many tokens did I use?" or "how close am I to my rate limit?". Tokenboard answers "how did my working day with agents go?":

| | Tokenboard | Usage CLIs (for example ccusage) | Rate-limit menu bar apps |
| --- | --- | --- | --- |
| Where it lives | macOS menu bar | Terminal, when you run it | macOS menu bar |
| Main question | How did my day go? | How many tokens and dollars? | How much of my limit is left? |
| Focus time, work density, workload reminders | Yes | No | No |
| Lines from your own git commits | Yes | No | No |
| Keeps history after logs are deleted | Yes, in a local ledger | No, it reads the logs that exist | Varies |
| Needs your Claude login or browser cookies | No, only the log folders | No | Often, for live limits |

Tokenboard does not show subscription rate limits; it only knows what is in your local logs.

### Does it slow down my Mac?

It is built to stay idle at rest: native file-system events instead of polling, no background helpers or daemons, and an automated gate that checks idle CPU, memory, threads and network sockets on every release.

### What happens to my history when Claude Code deletes old logs?

Tokenboard keeps its own aggregates, so your history stays after the source logs are gone. Logs deleted before Tokenboard first imported them cannot be recovered.

### Which systems does it support?

macOS 14 Sonoma or newer, on Apple silicon and Intel. Linux and Windows are in [beta](#what-beta-means).

## Build from source

On a Mac, this requires macOS 14 or newer and Apple's Swift 6 toolchain, and there are no third-party runtime dependencies. For Linux and Windows, see [CONTRIBUTING.md](CONTRIBUTING.md#shared-code-linux-and-windows).

```zsh
git clone https://github.com/Typiqally/tokenboard.git
cd tokenboard
swift test
TOKENBOARD_DISCORD_APPLICATION_ID=1543692689571192862 \
  Scripts/build-app.sh release universal
open .build/release/Tokenboard.app
```

The full release gate (import benchmark, runtime resource limits, entitlement checks) is documented in [CONTRIBUTING.md](CONTRIBUTING.md). The Discord application ID is public configuration and is needed only for release builds; see [Resources/Discord/README.md](Resources/Discord/README.md).

## Repository map

| Path | Purpose |
| --- | --- |
| [`Sources/TokenboardCore`](Sources/TokenboardCore) | Log parsing, aggregation, work density, insights, workload guard, pricing, git line counting, SQLite ledger, file monitoring |
| [`Sources/TokenboardAppLogic`](Sources/TokenboardAppLogic) | Everything the app does short of drawing it: app model, presentation text, preferences, alerts, Discord |
| [`Sources/TokenboardApp`](Sources/TokenboardApp) | Native AppKit/SwiftUI app: menu bar, popover, ⚙︎ menu, notifications |
| [`Sources/TokenboardLinux`](Sources/TokenboardLinux), [`Sources/TokenboardWindows`](Sources/TokenboardWindows) | The same for Linux, in GTK 4, and for Windows, in Direct2D |
| [`Resources`](Resources) | App metadata, pricing catalog, app icon, Discord mark, the font of the Linux and Windows apps |
| [`Tests`](Tests) | Core, lifecycle, presentation, migration, privacy and release-contract tests |
| [`Scripts`](Scripts) | Build, packaging, benchmarks and runtime gates |
| [`PRODUCT.md`](PRODUCT.md), [`DESIGN.md`](DESIGN.md) | Product purpose and the exact behaviour of every surface |

## Contributing

Contributions are welcome when they keep Tokenboard's boundaries: native macOS behaviour, explicit read-only folder grants, no prompt or response content stored, honest estimates and low idle resource use. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and [open an issue](https://github.com/Typiqally/tokenboard/issues) for bugs or focused proposals.

## Known limits

- Totals depend on the local log and database formats of the supported tools; unknown formats are skipped and reported.
- Codex responses carry no response ID, so a Codex response copied into a second log counts twice.
- Lines count only your own commits in repositories an agent worked in during the last 120 days; uncommitted work counts once it is committed.
- Days and hours always follow the time zone your Mac is in now, including after travel.
- The Mac app is ad-hoc signed and not Apple-notarized; the Windows installer is not signed.
