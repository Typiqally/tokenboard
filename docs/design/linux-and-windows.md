# Linux and Windows

Written 22 December 2026, after porting the core to Linux. Updated 30 December 2026, after building the Linux and Windows apps.

## Recommendation

Stay in Swift and write the logic once. Keep the macOS interface as it is and write a thin one for each other system: GTK 4 on Linux, and Windows' own interfaces on Windows. It was done in this order:

1. Done: the app's shared logic is in `TokenboardAppLogic`, which builds and is tested on Linux.
2. Done: the day view was tried on Linux in SwiftCrossUI and in GTK directly. GTK won; see [the trial](#the-toolkit-trial).
3. Built: the Linux app in GTK 4, installed from one file. The first-run and recovery screens are shared with macOS. Releases include it as a beta; it still needs a try on real computers, see [what is left](#what-is-left).
4. The core and the app logic are done on Windows. The app is built and installed from one file, and CI installs it, works it and removes it on Windows 11 and Windows Server 2022. Releases include it as a beta; it still needs a try on a real computer, see [what is left on Windows](#what-is-left-on-windows).

| Part | Lines | Written |
|---|---|---|
| `TokenboardCore` | about 23,500 | once |
| `TokenboardAppLogic`: app model, presentation text, alerts, Discord | about 7,100 | once |
| Views | about 1,500 | per system |
| Tray, menus, notifications, launch at login | about 1,400 | per system |

Tauri, Slint and similar toolkits would mean rewriting or wrapping the Swift code to avoid writing about 3,000 lines of interface twice.

## What works on Linux now

- `TokenboardCore` builds and its tests pass, apart from the checks of the macOS app bundle.
- `tokenboard today` imports the log folders it is given and prints today's tokens, API-equivalent cost and models. It takes Claude Code and Codex folders; the core reads the other tools on Linux too, but the command has no option for them yet.
- `TokenboardAppLogic` builds and its tests pass: importing, settings, alerts, the workload guard, everything the popover and menus say, and sharing on Discord over its local socket.
- Platform differences are in the `Platform` folders of both. The file guarantees are the same as on macOS: no symbolic link is followed in any part of a log's path, and a file is never replaced by a rename that should be exclusive. If the filesystem cannot promise that, the operation fails.

Measured in a container on an Apple silicon Mac, with 40,000 synthetic records in 8 files: the import took 2.5 s with 37 MB peak memory, and a later read took 39 ms with 34 MB. The stripped program is 4.6 MB plus the Swift libraries, or 60 MB with them built in; most of that is Foundation's language data.

### Limits

- **No event history.** inotify cannot replay changes missed while the watcher was stopped. After a restart the watcher rescans the folders it kept. Unchanged files are skipped, so this is cheap.
- **One watch per folder.** When `fs.inotify.max_user_watches` runs out, the remaining folders are found by the periodic check: 5 seconds for recent files, 15 minutes for new ones. This is logged once.
- **Compressed filesystems.** A backup is refused when a file takes less disk space than its size, as a guard against sparse files. Compression on btrfs or ZFS can look the same. This has not been tested there and should be before a release.
- **Two programs at once.** The app and `tokenboard today` may use the ledger together; one waits up to 5 seconds for the other.
- **git at `/usr/bin/git`.** Line counts look only there, as on macOS. NixOS keeps it elsewhere.
- **glibc 2.34 or newer** (Ubuntu 22.04, Debian 12, Fedora 35), for closing inherited files in child processes.

## One look for Linux and Windows

`Sources/TokenboardAppLogic/Look` holds what both apps draw with: `Look` the sizes, `LookText` the texts, `LookPalette` the colours, light and dark, and `LookIcon` the icons as path data. They follow the Mac app, which keeps Apple's own font, symbols and controls. Two things differ on purpose: green and orange text is darker, so it stays readable on a highlighted row, and the big number has straight ends.

**Font.** Inter 4.001 under the SIL Open Font License 1.1, cut down by `Scripts/generate-fonts.py` to four files of about 140 KB in `Resources/Fonts`, licence included. They have names of their own, "Tokenboard Sans" and "Tokenboard Display", so an Inter the user installed never takes their place. Only the app sees them; without them, text takes the system's font.

**Still the system's.** Menus, folder pickers, window corners, the larger text setting on Linux, and high contrast on Windows.

## Linux tray app

```text
Sources/TokenboardLinuxSystem/  the tray icon, notifications, screen lock, start at login, online checks; no window
Sources/TokenboardLinux/        the window, its menu and dialogs, in GTK 4
Sources/CGtk/                   GTK's C interface for Swift, with the few calls Swift cannot make itself
Resources/Linux/                the launcher entry, the tray's icons and the app's own, drawn by Scripts/generate-linux-icons.sh
```

**Shared logic.** `AppServices` builds the ledger, the import and the price list the same way for both apps. `AppModel` publishes its state; `observeState` redraws the tray and, while it is visible, the window. The texts of every page, menu and tooltip come from `TokenboardAppLogic`.

**Tray.** The app implements StatusNotifierItem and its menu over D-Bus, under the `org.kde.*` names every desktop uses, with no library. KDE, Xfce and others show it as is: a click opens the window, a right click the menu. GNOME needs the AppIndicator extension, which Ubuntu includes. It opens the menu on a click, so the menu holds the day's answers and leads to each page. Without the extension there is no icon; the launcher opens the window, which has everything. Nothing has to be installed beside the app.

**Window.** With a tray icon it is a popover, as on macOS: beside the icon, without a close button or a place in the taskbar, and closed by Escape or a click elsewhere. `PopoverPlacement` in the shared code works out the place, `TrayPlacement` applies it. Under X11 it stands under the pointer that clicked the bar. Wayland does not tell the pointer, so there it takes the bar's far end, where trays are: the top right on GNOME, the bottom right elsewhere. Wayland also lets no app place its window, so the app asks GTK for X11, which Wayland desktops offer through Xwayland; `GDK_BACKEND=wayland` undoes that and gives an ordinary window. The first run, a damaged ledger and a desktop without a tray get an ordinary window too, in the middle of the screen. Which one is due is known a moment after the start, so the app waits up to a second for that before it opens; a window that turns out to be the first run later moves to the middle of the screen. A hidden window does no work.

**Memory.** GTK loads the graphics driver at the start, window or not. `SoftwareRendering` keeps it out, which lowered private memory from 43 to 12 MB and threads from 44 to 7. Swift's own libraries are built in.

**Going online.** Foundation on Linux cannot read an answer in pieces, and would load a network library into an app that stays in the background. `GitHubChecks` runs `/usr/bin/curl` with fixed arguments instead, at most once a day each, after the same question as on macOS.

**Packaging.** `Scripts/package-linux.sh <version>` makes a `.deb` of 19 MB and a `.tar.gz` that unpacks into `~/.local`. They need GTK 4.14 and glibc 2.38 or newer: Ubuntu 24.04, Debian 13, Fedora 40. Flatpak isolates apps from the home folder, so reading `~/.claude` would need an explicit permission.

**Checks.** `Scripts/test-linux.sh` runs every test with a virtual screen, the real window included. `Scripts/verify-linux-package.sh` starts an installed copy in an empty home and fails over 1% CPU, 40 MB private memory, 24 threads, any network connection or any program it starts.

### What is left

- A try with a graphics card, a screen with fractional scaling, and two screens. The installed package ran on GNOME 46 and KDE Plasma 5.27, under X11 and Wayland, on virtual screens: first run, the popover's place, closing by a click on another app, by Escape and by the tray, the menus, Quit with a notification showing, dark mode, and double scale on KDE.
- On GNOME a click on the empty desktop leaves the popover open where no extension draws desktop icons, because GNOME then keeps the focus where it was.
- What Xwayland costs: GNOME starts it when no other app has, and text can be less sharp on a screen with fractional scaling. GTK 5 will drop X11. KDE, Sway and COSMIC have the layer shell protocol for this; GNOME has nothing.
- Discord as a Flatpak or Snap is found when its folder exists at the app's start, and otherwise when the computer next wakes.

### The toolkit trial

The same day view, over the shared `AppModel` and synthetic days, written once in SwiftCrossUI 0.11.0 and once in GTK 4 directly. Release builds with Swift 6.4 in an arm64 Ubuntu 24.04 container, software rendering, 10 minutes each:

| | SwiftCrossUI | GTK 4 directly |
|---|---|---|
| Average CPU at idle | 0.75% | 0.13% |
| Wake-ups a second at idle | 20 | 1 |
| Private memory at idle | 40.9 to 43.0 MB, still rising | 37.0 MB, flat |
| Private memory, 5 updates a second | 45 to 131 MB, still rising | 38.8 to 39.0 MB |
| Average CPU, 5 updates a second | 44% | 2.2% |
| Screen reader | reads the text; a chart cannot be given a description | reads the text and both charts' descriptions |
| Packages needed beyond our own | 13 | none |
| Code for the view | 175 lines | 140 lines |

The bar was flat memory, idle CPU under the macOS gate of 1%, and a view a screen reader can read. SwiftCrossUI meets only the second. Its known leaks ([#818](https://github.com/moreSwift/swift-cross-ui/issues/818), [#790](https://github.com/moreSwift/swift-cross-ui/issues/790)) fit what was measured: about 35 KB for each update. It also polls Swift's main queue every 50 ms. Version 0.11.0 did not resolve as published, because two of its Android packages clash.

For the GTK app, run Swift's main actor from GTK's loop: watch the descriptor from `_dispatch_get_main_queue_handle_4CF` and call `_dispatch_main_queue_callback_4CF` when it becomes readable. Read the descriptor first, or the loop spins at 80% CPU. These two functions are what Foundation's own run loop uses, but they are not a documented interface, so test them with each new Swift version.

Not measured: a real desktop with a graphics card, a tray icon, and Orca itself. The screen reader result is the accessibility tree that Orca reads.

## Windows

`TokenboardCore`, `TokenboardAppLogic`, the `tokenboard` command and the app build on Windows with Swift 6.4.4. Data goes in `%LOCALAPPDATA%\Tokenboard`. It needs Windows 10 version 1809 or later.

### The app

```text
Sources/CWindowsUI/               every call to Windows, in C++, behind a header without Windows types
Sources/TokenboardWindowsSystem/  the loop, notifications, screen lock, start with Windows, online checks; no window
Sources/TokenboardWindows/        the views, the popover, the setup window, dialogs and menus
Resources/Windows/                the manifest and the installer's script
```

**Look.** The same popover as on macOS, in [the look it shares with Linux](#one-look-for-linux-and-windows), beside the notification icon. A click on the icon opens it, a click elsewhere or Escape closes it. The first start and a damaged ledger have an ordinary window of their own. The menus are Windows' own; dialogs are drawn in the same type, with Windows' buttons.

**Views.** `Toolkit` is a small set of views: text, pictures, rows, columns, tables, buttons and scrolling. They are built from the shared presentation and replaced only when it changes. The window keeps what has to last, such as the keyboard's place. Every view a user can read or press is told to screen readers through UI Automation.

**Footprint.** The popover's window and Direct2D exist only while it is open. Drawing is in software: a small window that rarely changes is not worth the memory of a graphics driver. Windows wakes the app for its events; the only timer of its own waits for midnight.

**Main actor.** Swift's main queue is served from Windows' message loop with the two undocumented functions named in [the trial](#the-toolkit-trial). `SystemPartsTests` checks them and that the loop sleeps. Menus and pickers run a loop of their own, so they are opened from the loop and never from a task.

**Going online.** `CurlChecks` runs the `curl.exe` that comes with Windows, with the rules of Linux's `GitHubChecks`. It is in the shared code, so Linux can use it too.

**Packaging.** `Scripts/package-windows.ps1 <version>` makes one installer. It installs for the signed-in user without an administrator, and asks a running copy to end first. Removing the app keeps the history. It is not signed, so Windows warns when it is downloaded.

**Checks.** `Scripts/verify-windows-package.ps1` installs it on a CI runner, goes from the first start to each page through what a screen reader sees, and removes it. With only the icon it fails over 1% CPU, 40 MB private memory or 32 threads. It also fails when the app goes online before the user agreed. It sets the time zone to one where it is about noon, so the made-up work is always today's. In between, `Scripts/windows-desktop-tools.ps1` uses the desktop with a real mouse: a notification, notifications turned off in Windows, the icon behind the arrow and on the taskbar, both menus, a click elsewhere, Enter, dark mode, a scaled screen, a restart of File Explorer and Quit. The pictures it takes are kept with the run.

It passed on 30 December 2026. The program is 88 MB, the installer 21 MB.

| | With only the icon | With the window open |
|---|---|---|
| Windows Server 2022 and 2025 | 0.0 to 0.1% CPU, 5 to 6 MB, 11 threads | 9.5 to 10 MB |
| Windows 11 on Arm, through its translation of x64 programs | 0.0 to 0.1% CPU, 15 to 30 MB, 12 to 14 threads | 22 to 37 MB |

### How the core does it

The logic is the same code as on macOS and Linux. What differs is behind the `Platform` folders, over a small C target, `CWindowsSupport`:

| Area | On Windows |
|---|---|
| Files relative to an open folder | `NtCreateFile` with the folder's handle, refusing every link, junction and other reparse point; file IDs in place of inode numbers; an access list for the owner alone in place of modes |
| Rename and remove | By handle, and only over an existing file when asked to |
| Running git | `CreateProcess` in a job object, so the whole tree ends together, with only the wanted handles inherited |
| File events | `ReadDirectoryChangesExW`: one watch for each log folder and one for its parent, on one sleeping thread |
| Discord | A named pipe, used only when its owner is the same user |
| Hashing and random numbers | Windows' own CNG |
| SQLite | Built in, from the copy the Swift project uses, because the one in Windows differs with its version |

### Windows limits

- **Folders on another computer, WSL's included,** may report no changes. The periodic check finds them: 5 seconds for recent files, 15 minutes for new ones.
- **No event history.** As on Linux, a restart rescans the folders.
- **Menus have no tooltips,** so an item that is greyed out, such as Discord in a build without its number, does not say why.
- **arm64 has not been built.** Swift supports it; CI builds x64, which Windows 11 also runs on arm64.

### What is left on Windows

- `package-windows.ps1` depends on a switch of the SQLite package. That package asks for the shared copy of Swift's library, which clashes with the one inside the program, and leaves it out only for one of its own CI jobs, by name. Check it when that package's version changes.
- Only seen on virtual machines. There Windows 11 rounds no corners, so those of the popover are still to be seen.
- Not seen working yet, only read and compiled: dialogs over a window that closes, a second screen, and noticing that Discord starts or ends.
- A try on Windows 11 on a real computer: with an x64 processor, two screens, a graphics card, Narrator and Discord.
- Signing the installer, which needs a certificate. Until then SmartScreen warns about it.

### Toolkit

The same small view (nine lines of text and a chart of 24 bars, made-up numbers) was built from Swift with three toolkits and measured on 2026-12-30. Each program sat in the notification area for a while, opened its window, and closed it again. Memory is what the program alone uses (private working set). Each was measured twice, with nearly the same result except for GTK, where both are given.

| | Win32, Direct2D and DirectWrite | WinUI 3 | GTK 4 |
|---|---|---|---|
| Memory: icon only / open / closed again | 1.9 / 4.0 / 2.5 MB | 8.2 / 13.0 / 12.9 MB | 13.0 / 14.2 / 14.2 and 9.0 / 10.2 / 10.2 MB |
| Threads: icon only / closed again | 4 / 1 | 15 / 18 | 18 / 13 |
| CPU while idle | 0.0% | 0.0% | 0.0% |
| To ship, besides Swift's own libraries | Nothing | Bindings of about 120 MB in the program, and Microsoft's runtime (60 MB installer) | 29 libraries, 35 MB |
| Release build | 11 seconds | 16 minutes | Seconds, after installing GTK |
| Looks like Windows | What we draw | Yes | No |
| Screen readers | We write the UI Automation provider | Built in | Has to be switched on |
| Swift support | Windows' own C interface | A community package tied to a preview of an old runtime | Same C interface as on Linux |

Swift's libraries add 56 MB, 22 MB compressed, to each of them; 37 MB is Unicode data. Building them into the program makes no difference in size, but leaves one file, and used slightly less memory (1.6 / 3.6 / 2.1 MB).

**Recommendation: Win32, with Direct2D and DirectWrite.** It uses a quarter of the memory of WinUI 3 while waiting, gives most of what the window took back when it closes, and needs nothing installed. The menus and the notification icon are Windows' own. The price is that the popover's layout, focus and UI Automation provider are ours to write and test. The models, words and presentation stay shared, as on Linux.

GTK would share the drawing code with Linux, but looks foreign on Windows, uses about five times the memory and ships 35 MB more. WinUI 3 would be the choice if its look mattered more than its footprint, and Swift had official bindings.

Limits of the measurement: a GitHub runner with Windows Server 2022 and no graphics card, not Windows 11 on a real computer. A graphics driver adds memory to all three. The programs hold no ledger or logs, so the app itself will use more than this.
