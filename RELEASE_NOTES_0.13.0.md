# Tokenboard 0.13.0

Tokenboard now runs on Linux and Windows too. Both apps are in beta. They count with the same code as the Mac app, so the same logs give the same day.

## What's new

- **Tokenboard for Linux (beta).** For Ubuntu 24.04, Debian 13, Fedora 40 and newer, on x64 and Arm. One file to install: a `.deb`, or a `.tar.gz` for other distributions. The dial sits in the tray of KDE, Xfce and others, and on Ubuntu. GNOME elsewhere shows no tray without its AppIndicator extension; open Tokenboard from the launcher there.
- **Tokenboard for Windows (beta).** For Windows 10 version 1809 or newer and Windows 11. One installer, for you alone, without an administrator. The dial sits beside the clock, at first behind the arrow. Computers with an Arm processor need Windows 11.
- **One look.** The front page and every page behind it have the Mac app's layout, colours and icons, in light and dark. Menus, folder pickers and larger text are your system's own.
- **The same promises.** Your usage stays on your computer. The only downloads are the price list and the newest version number, and only after you allow them.

[How to install each of them](https://github.com/Typiqally/tokenboard#install)

## What beta means

Every change is tested on Ubuntu 24.04, Windows 11 and Windows Server 2022, but only on virtual machines: not yet on ordinary computers, with a graphics card or a second screen. Discord sharing on Windows and the Narrator screen reader have not been tried. The Windows installer is not signed yet, so Windows warns that it does not know the publisher; the README says how to check the file first. Please [report what looks off](https://github.com/Typiqally/tokenboard/issues).

## On the Mac

The Mac app looks and works as in 0.12.0. One fix: a refresh no longer waits for reminders to be delivered before it counts as finished.

The database format is the same as in 0.12.0, so your history stays as it is. Homebrew users run `brew upgrade --cask tokenboard`; remove quarantine from the upgraded app again, as on first install.

## Agent-owned acceptance record

- Performer: Claude Code coding agent (Claude Opus 5.6)
- Date: 2026-12-31
- Tested source commit: `f5d9d95ac39bc4ec15fb22abc9b5887706a71a24`. The tagged commit adds only this record and a change to the script that checks the Windows installer.
- Isolation: a separately identified, ad-hoc-signed copy of the release app (`com.tokenboard.Tokenboard.ResourceGate.*`) with a private Application Support directory and empty inputs. Release acceptance did not access real source logs, the real Tokenboard ledger, or a real Discord account.
- Automated suite on macOS: 1,026 tests, counting the opt-in ones that skip themselves, 0 failures. This covers synthetic incremental import, deletion retention, upgrades from every prior schema, Discord payloads and local IPC, clear-on-disable, unavailable and Retry.
- Synthetic 5,100-file import benchmark: 6.00 seconds of processor time, 16.81 seconds elapsed on a busy machine; 38,748,160 bytes maximum RSS. Passed the 8-second processor time and 512-MiB limits. Measured in turn with 0.12.0, five runs each: median 3.39 seconds against 3.50.
- Five-minute native idle gate: 0.051% average and 4.5% maximum sampled CPU; 107,424 KiB peak RSS; 32,481 KiB peak footprint; 1,328 KiB footprint growth; 42 file descriptors; 5 threads; no child process; no network socket; prompt shutdown.
- Release bundle: version 0.13.0 (build 24), universal arm64/x86_64, valid signature, expected unsandboxed local-IPC entitlement boundary.
- Tooling contracts and patch whitespace checks passed.
- Linux and Windows: GitHub Actions ran the tests on Ubuntu 24.04 (x64 and Arm) and Windows Server 2022. It then installed the Linux package on both and checked its start and idle use, and installed, used and removed the Windows app on Windows Server 2022 and Windows 11 on Arm (checks of [pull request 11](https://github.com/Typiqally/tokenboard/pull/11)).
- Acceptance logs are retained in `.build/artifacts/0.13.0-acceptance/` in the release workspace.

**Full changelog:** https://github.com/Typiqally/tokenboard/compare/v0.12.0...v0.13.0
