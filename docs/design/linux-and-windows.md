# Linux and Windows

Written 22 December 2026, after porting the core to Linux. Updated 30 December 2026, after moving the app logic out of the Mac app and trying one view on Linux.

## Recommendation

Stay in Swift and write the logic once. Keep the macOS interface as it is and write a thin one for each other system: GTK 4 on Linux, and later a native one on Windows. Do them in this order:

1. Done: the app's shared logic is in `TokenboardAppLogic`, which builds and is tested on Linux.
2. Done: the day view was tried on Linux in SwiftCrossUI and in GTK directly. GTK won; see [the trial](#the-toolkit-trial).
3. Build the Linux app in GTK 4.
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
- **One program at a time.** The ledger has no wait for a lock held by another process. A tray app and the command running together need one, or the command should ask the app.
- **git at `/usr/bin/git`.** Line counts look only there, as on macOS. NixOS keeps it elsewhere.
- **glibc 2.34 or newer** (Ubuntu 22.04, Debian 12, Fedora 35), for closing inherited files in child processes.

## Linux tray app

**Shared logic.** `AppModel` publishes its state through Observation, and `observeState` for what is drawn another way, such as a tray icon. The app hands it what only the system can do: a folder picker, the clipboard, showing files, notifications, the screen lock and a way to remember access to a folder. `Sources/TokenboardApp/MacAppModel.swift` does that for macOS. The online checks work the same way: the shared code decides when to check, and the Mac app's `GitHubClient` makes the request. It reads the answer in pieces, which Foundation on Linux cannot do, so Linux needs its own. Linux still needs its own versions, and a data folder: use the one `tokenboard today` uses.

**Toolkit.** GTK 4, called directly from Swift. See [the trial](#the-toolkit-trial).

**Tray.** Implement `org.freedesktop.StatusNotifierItem` over D-Bus. KDE shows it as is. GNOME needs the AppIndicator extension, which Ubuntu includes. Without it there is no icon, so the app also needs a normal launcher.

**No popover beside the icon.** Wayland does not let an app place its own window. Expect a small normal window, with the main number in the tray menu. This differs from macOS, so it needs a mockup round first.

**Packaging.** Start with a `.deb` and a tarball with the Swift libraries built in. Flatpak isolates apps from the home folder, so reading `~/.claude` would need an explicit permission.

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
