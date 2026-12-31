# Contributing to Tokenboard

Tokenboard's main constraints are part of the product: one native macOS process, local-only data, explicit read-only source grants, content-free persistence, and low idle resource use. A convenient implementation is not acceptable if it weakens those boundaries.

## Automated verification gate

Use macOS 14 or newer with Apple's Swift 6 toolchain. No package install is required by the macOS build or its CI job.

```zsh
swift test --parallel
Scripts/benchmark-import.sh
Scripts/test-tooling-contracts.sh
TOKENBOARD_DISCORD_APPLICATION_ID=<public-app-id> Scripts/build-app.sh release universal
Scripts/verify-entitlements.sh .build/release/Tokenboard.app
Scripts/verify-runtime-resources.sh .build/release/Tokenboard.app
git diff --check
```

These commands are the release-quality gate and are owned by automation. The import benchmark enforces a ceiling of 8 seconds of processor time and 512 MiB for a synthetic 5,100-file import. It counts processor time because time on the clock depends on what else the machine is doing, and passes when one of three runs is within the limit. It does not notice time spent only waiting, such as for the disk; the elapsed time it prints does. The runtime gate launches an isolated copy of the built app under a separate bundle identifier and enforces idle CPU, peak resident memory, footprint growth, file-descriptor, thread, child-process, network-socket, and shutdown limits. Growth is read from the footprint, the memory the app itself holds, because macOS takes resident memory back from an idle app when other programs need it. Thresholds can be tightened through the documented environment variables in each script, but a release must not weaken them to obtain a pass.

CI runs once per change: for every push to a pull request, drafts included, and for every push to `main`. A newer push to a pull request cancels the run before it; runs on `main` always finish. A branch without a pull request is not tested, so open a draft to have it tested.

Its jobs run side by side, and each should end within five minutes. A pull request runs on Intel Macs, because GitHub often has no Apple silicon one free, and checks a debug build of the app. The run on `main` and the release use Apple silicon, build the optimized universal app and run the import benchmark, whose limit is for Apple silicon. So a problem that only Apple silicon or the optimized app has, or a slower import, shows on `main`. The Linux jobs keep swift-crypto compiled between runs, never Tokenboard's own code; after a change to `Package.swift` or the Swift version they compile it once more, and that run takes longer. When a macOS job ends after 15 minutes without a single step, GitHub had no Mac to run it on: run it again.

Opening the app for a quick visual smoke check is useful but optional. It is never evidence for performance, resource, security, or release acceptance, and the user is not responsible for those gates.

Develop behavior test-first. Parser fixtures must be synthetic and content-free: no copied prompts, responses, tool data, project names, real paths, repository URLs, branches, or real session IDs. Use obviously synthetic stable identifiers only where parser behavior requires them. Every database migration needs an upgrade test from every prior supported schema and must demonstrate that usage and price totals are preserved unless the migration documents a deliberate semantic correction.

Any new entitlement or privacy-boundary change requires an explicit security review. Tokenboard is intentionally unsandboxed for same-user Discord IPC, but must remain signed without privilege entitlements. The only internet access is the two disclosed downloads, in `GitHubClient` on macOS, `GitHubChecks` on Linux and `CurlChecks` on Windows; `Scripts/test-tooling-contracts.sh` fails when another file uses one of the usual network APIs, which does not replace review. Changing what is requested or sent requires raising `OnlineCheckDisclosure.version`, so every user is asked again, and updating PRIVACY.md. Do not add helper executables, daemons, XPC services, web views, analytics, telemetry, or third-party runtime dependencies. The only processes Tokenboard runs are the system `/usr/bin/xcode-select` and `/usr/bin/git` for Count lines from git, through `GitLineCounter` (no shell, fixed arguments, a minimal environment, timeouts and output caps), and on Linux and Windows the system's `curl` for the two downloads under the same limits; do not add others. IPC code must accept only same-user Unix sockets, keep payload fields allowlisted, and never add Discord authentication. Pricing entries must cite official first-party provenance URLs and explicit effective dates; uncertainty stays unpriced.

CI and tagged releases read the same public ID from the `TOKENBOARD_DISCORD_APPLICATION_ID` GitHub Actions repository variable. It is public configuration, not a secret. Keep the variable aligned with Tokenboard's shared Discord application and its Rich Presence assets, which are the images in `Resources/Discord`; see `Resources/Discord/README.md` to regenerate or replace them.

## Updating prices

Released versions read `Resources/tokenboard-pricing.json` from `main` about once a day, so pushing a change to it is a release to every user who allows the check. No app release is needed.

1. Edit prices, aliases or exchange rates. Every price needs its official source URL and effective date; end the old rate and start a new one instead of changing the past.
2. Set `generatedAt` to the current UTC time and give `catalogID` a new name. Apps ignore a list that is not newer than theirs, and refuse one dated more than a day ahead.
3. Run `swift test --filter BundledCatalogTests` (its expected values change with the list) and push to `main`.

To take back a mistake, publish the corrected list with a later `generatedAt`; restoring the old file alone does nothing. To withdraw a model, keep it with its aliases and an empty `rates` list: a deleted one stays in the lists of users who added prices of their own.

Released versions must stay able to read the file: keep its path, schema version 2 and the source hosts they accept (`ModelVendor.swift`). A version leaves out models listed under a tool it does not know, but refuses the whole list for anything else it cannot check. A new schema or source host needs a new file, read by new versions, next to this one.

## Shared code, Linux and Windows

`TokenboardCore` and `TokenboardAppLogic` also build on Linux, with a GTK 4 app and a small `tokenboard today` command on top. Use Swift 6.4 on Ubuntu 24.04, or the image CI uses (`swift:6.4-noble`).

```bash
sudo Scripts/install-linux-dependencies.sh
Scripts/test-linux.sh
TOKENBOARD_DISCORD_APPLICATION_ID=<public-app-id> Scripts/package-linux.sh <version>
Scripts/verify-linux-package.sh /usr/bin/tokenboard-app
```

Run them as an ordinary user: root passes permission checks the tests expect to fail. To look at the window, set `TOKENBOARD_WINDOW_SNAPSHOT_DIR` to an existing folder and run `Scripts/test-linux.sh --filter testRenderWindowForDesignReview`. After changing the dial's shape, run `Scripts/generate-linux-icons.sh`.

On Windows, use Swift 6.4.4 from swift.org, which needs Visual Studio's C++ tools and a Windows SDK. `swift test` builds everything, SQLite included, and runs the tests with real windows; tests of symbolic links need Developer Mode or an administrator. `swift run tokenboard-app` starts the app. The same `TOKENBOARD_WINDOW_SNAPSHOT_DIR` with `swift test --filter testRenderWindowForDesignReview` draws its windows. The installer also needs Inno Setup 6:

```powershell
$env:TOKENBOARD_DISCORD_APPLICATION_ID = '<public-app-id>'
Scripts/package-windows.ps1 <version>
```

`Scripts/verify-windows-package.ps1` installs, works and removes that installer for the signed-in user, so it only runs on CI.

Put code in `TokenboardApp`, `TokenboardLinux` or `TokenboardWindows` only when it draws or needs that system; everything else goes in `TokenboardAppLogic`, with its tests. Mark what the app uses as `package`. Keep platform differences in the `Platform` folders rather than adding `#if` to the logic. Linux builds use Apple's swift-crypto and the system's GTK, and Windows builds the Swift project's copy of SQLite; macOS builds have no dependencies. The state of the port and what comes next are in [docs/design/linux-and-windows.md](docs/design/linux-and-windows.md).

## Public release packaging

`Scripts/package-release.sh <version>` builds the universal app, verifies its entitlements, and publishes a new zip plus SHA-256 sidecar without overwriting an existing artifact. `Scripts/package-linux.sh <version>` does the same for Linux; it makes a `.deb` and a `.tar.gz` for the processor it runs on. `Scripts/package-windows.ps1 <version>` makes the Windows installer, which is not signed.

Pushing a tag `v<version>` builds, checks and publishes all of them as one release. `.github/workflows/packages.yml` builds, installs and tries the Linux and Windows files, and CI runs the same file for every change. `Scripts/verify-release-files.sh` then refuses a release that misses a file, has one too many, or has one that differs from its checksum. Nothing is published unless every system passes, so when GitHub had no machine for a job, run the failed jobs of that release again.

## Agent-owned release acceptance

The coding agent performing a release owns every required acceptance check. Do not delegate release verification to the user or make a tagged release depend on the user opening Tokenboard, granting folders, inspecting Activity Monitor, or exercising Discord. The agent must run the automated verification gate above and retain its output before creating the tag.

For the native idle interval, run the release app through the isolated runtime gate for five minutes:

```zsh
TOKENBOARD_RESOURCE_SAMPLE_SECONDS=300 \
  Scripts/verify-runtime-resources.sh .build/release/Tokenboard.app
```

The gate's separately identified app copy and private Application Support directory are the native evidence for idle CPU, stable memory, process count, network sockets, file descriptors, threads, shutdown, and separation from the real Tokenboard ledger. `swift test` supplies deterministic synthetic coverage for FSEvents and metadata reconciliation, incremental import and deletion retention, history-refresh coalescing, Discord preview payloads, real Unix-socket IPC framing, clear-on-disable, unavailable status, and Retry. `Scripts/benchmark-import.sh` supplies the recorded synthetic initial-import processor time and peak resident memory.

Release notes must identify the agent as the performer, the tested commit, the isolated app identity/data boundary, the import benchmark measurements, the five-minute runtime measurements, and the pass/fail result for the synthetic incremental/deletion and Discord acceptance tests. A visual UI smoke check remains optional and cannot replace or weaken these gates.

## Explicit local aggregate audit

`Scripts/audit-local-usage.sh` is an optional, read-only, bounded live-source diagnostic. It requires `jq` and `sqlite3`; the script does not install either. A user must first grant/select the real roots in Tokenboard, use Reveal Local Data to identify the ledger, then quit Tokenboard so the main database is checkpointed before explicitly invoking the audit with all three variables:

```zsh
TOKENBOARD_CLAUDE_AUDIT_ROOT="/absolute/granted/claude/root" \
TOKENBOARD_CODEX_AUDIT_ROOT="/absolute/granted/codex/root" \
TOKENBOARD_LEDGER_AUDIT_PATH="/absolute/revealed/ledger.sqlite" \
Scripts/audit-local-usage.sh
```

The script never mutates source logs or the ledger. It opens each discovered path with `nofollow` and `nonblock`, checks the opened descriptor, and parses only that descriptor. It refuses more than 20,000 files, any file over 64 MiB, more than 512 MiB of source data, or a ledger over 1 GiB. It also refuses unsupported or ambiguous shapes, including non-content-safe model identifiers and timestamps outside its strict canonical UTC subset.

Parser bookkeeping lives in a private temporary directory and is removed on exit. A mismatch prints only content-safe provider/model/metric aggregates. `No differences found by the bounded live-source diagnostic` means only that this deliberately narrower comparison found no difference. It is not proof of Tokenboard equivalence: the script does not reproduce full discovery, source probing, checkpoint, replacement, deletion, or already-ingested-history semantics. Deleted or replaced logs and durable history can legitimately produce a mismatch. Never use the result as authorization to rewrite source logs or the Tokenboard ledger.

## Explicit log structure probe

`Scripts/probe-log-structure.sh` is an optional, read-only, bounded diagnostic that checks the record-shape assumptions behind the parsers (prompt, tool, edit, turn, and subagent records) against real logs without revealing them. It requires `jq`. A user explicitly invokes it with one or both roots:

```zsh
TOKENBOARD_CLAUDE_PROBE_ROOT="/absolute/claude/root" \
TOKENBOARD_CODEX_PROBE_ROOT="/absolute/codex/root" \
Scripts/probe-log-structure.sh
```

It opens each discovered path with `nofollow` and `nonblock` and samples at most 50,000 files and 8 GiB of source data, skipping any file over 256 MiB without reading it. The report states how many files were skipped and whether the sample was truncated at a limit. It prints only counts next to names taken from its own allowlists, plus digits-only CLI minor versions. Prompts, responses, tool content, paths, session, message, and model identifiers never reach its output. Identifiers it compares across files stay in a private temporary directory that is removed on exit. The report is shareable, but it is a narrower simulation than the app's parsers and is not proof of ledger equivalence.

Agents and automated contributors must not run this audit or the structure probe against any coding agent's real log roots, self-grant access to real paths, or open the installed app for a user. Release acceptance may launch only the separately identified bundle created by the runtime gate, with its private data directory and synthetic or empty inputs. It must not read, grant, modify, or delete the user's real source logs or Tokenboard ledger, and it must remove temporary app data and synthetic roots afterward. All automated verification must use only checked-in or generated synthetic fixtures and an isolated app identity.
