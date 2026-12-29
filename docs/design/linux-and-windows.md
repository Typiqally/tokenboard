# Linux and Windows

Written 22 December 2026, after porting the core to Linux. Updated 29 December 2026, after moving the app logic out of the Mac app.

## Recommendation

Stay in Swift and write the logic once. Keep the macOS interface as it is and write at most one more interface, for Linux and Windows together. Do them in this order:

1. Done: the app's shared logic is in `TokenboardAppLogic`, which builds and is tested on Linux.
2. Try one view in SwiftCrossUI on Linux and measure it. Decide on the toolkit from that result.
3. Build the Linux app.
4. Port the core to Windows, then add the Windows shell.

| Part | Lines | Written |
|---|---|---|
| `TokenboardCore` | about 23,500 | once |
| `TokenboardAppLogic`: app model, presentation text, alerts, Discord | about 7,100 | once |
| Views | about 1,500 | SwiftUI for macOS, once more for Linux and Windows |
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

**Toolkit.** SwiftCrossUI is the candidate: views much like SwiftUI, on GTK 4 for Linux and WinUI for Windows. It is not proven for this. It has no tray support, no accessibility modifiers were found, and it has open reports of memory growth ([#818](https://github.com/moreSwift/swift-cross-ui/issues/818)) and a GTK leak ([#790](https://github.com/moreSwift/swift-cross-ui/issues/790)), which matter in a program that runs for weeks. Build the day view and leave it running with live updates. Accept it only if memory stays flat, idle CPU stays under the macOS gate, and a screen reader can read it. Otherwise write GTK directly with Adwaita for Swift, and a separate Windows interface.

**Tray.** Implement `org.freedesktop.StatusNotifierItem` over D-Bus. KDE shows it as is. GNOME needs the AppIndicator extension, which Ubuntu includes. Without it there is no icon, so the app also needs a normal launcher.

**No popover beside the icon.** Wayland does not let an app place its own window. Expect a small normal window, with the main number in the tray menu. This differs from macOS, so it needs a mockup round first.

**Packaging.** Start with a `.deb` and a tarball with the Swift libraries built in. Flatpak isolates apps from the home folder, so reading `~/.claude` would need an explicit permission.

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

The interface adds a notification-area icon and, if SwiftCrossUI is used, a fix for its open crash with Windows accessibility tools ([#787](https://github.com/moreSwift/swift-cross-ui/issues/787)).
