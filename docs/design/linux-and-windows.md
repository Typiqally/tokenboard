# Linux and Windows

Written 22 December 2026, after porting the core to Linux. Updated 30 December 2026, after building the Linux app.

## Recommendation

Stay in Swift and write the logic once. Keep the macOS interface as it is and write a thin one for each other system: GTK 4 on Linux, and later a native one on Windows. Do them in this order:

1. Done: the app's shared logic is in `TokenboardAppLogic`, which builds and is tested on Linux.
2. Done: the day view was tried on Linux in SwiftCrossUI and in GTK directly. GTK won; see [the trial](#the-toolkit-trial).
3. Built: the Linux app in GTK 4, installed from one file. The first-run and recovery screens are shared with macOS. Before a release it needs a try on real desktops; see [what is left](#what-is-left).
4. Port the core to Windows, then add the Windows shell.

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

## Linux tray app

```text
Sources/TokenboardLinuxSystem/  the tray icon, notifications, screen lock, start at login, online checks; no window
Sources/TokenboardLinux/        the window, its menu and dialogs, in GTK 4
Sources/CGtk/                   GTK's C interface for Swift, with the few calls Swift cannot make itself
Resources/Linux/                the launcher entry and the icons, drawn by Scripts/generate-linux-icons.sh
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

## What Windows needs beyond this

Swift itself supports Windows. The core does not build there yet, because it relies on POSIX calls that Windows lacks:

| Area | Today | On Windows |
|---|---|---|
| Ledger backup, migration and recovery; pricing folder | `openat`, `fstatat`, `unlinkat`, `mkdirat` relative to an open folder, with owner and mode checks | File handles opened with `FILE_FLAG_OPEN_REPARSE_POINT`, file IDs in place of inode numbers, access control lists in place of modes |
| Exclusive rename | `renameatx_np`, `renameat2` | `SetFileInformationByHandle` without the replace flag |
| Reading a log safely | no symbolic links in any part of the path | Also junctions and other reparse points |
| Running git | `posix_spawn` in its own process group, `poll`, signals | `CreateProcess` in a job object, so the whole tree can be ended |
| File events | FSEvents, inotify | `ReadDirectoryChangesW`, which watches a whole tree with one handle |
| Paths | `/` at the start means absolute | Drive letters, backslashes, names that ignore case |
| SQLite | system library | Bundled, because Windows has none to link to |

The first row is the largest. About 100 lines in six files call POSIX directly, and the recovery code depends on their exact guarantees. Move those calls behind a small folder type first, on macOS and Linux with their tests, then write the Windows version. Do not start by adding `#if os(Windows)` to the recovery code.

The interface adds a notification-area icon and native views. GTK also runs on Windows, but it does not look native there and has to be shipped with the app; decide when the core builds.
