# Product

## Register

product

## Users

Tokenboard is for macOS developers who use Claude Code, Codex or another coding agent for their work and want a quick, private read of how their working day went: how long they were in focus with an agent, how much the agent did, and what it cost in tokens.

## Product Purpose

Tokenboard locally scans user-approved coding-agent history folders and reduces them to deletion-resistant, content-safe aggregates: daily and hourly token totals, five-minute activity slices, and daily agent activity (tasks, tool calls, lines changed). One popover shows a single local day — today or any of the six before it — with estimated focus time, its focus blocks on a timeline, exact tokens with an API-equivalent estimate, tasks, tool calls, lines changed, and a seven-day focus strip. Success means the day is fast to read, historically defensible, explicit about estimates and unpriced usage, and effectively idle between local filesystem events.

Token scope is a persistent All / Input / Output preference, defaulting to All. Input includes every normalized input category, including cache reads, cache writes, and unclassified input; Output includes output once, with no additional reasoning count. The selection applies to token totals and API-equivalent estimates. Focus time is derived from activity slices and is the same in every scope. Discord presence and pricing coverage diagnostics use all token categories.

## Brand Personality

Simple, clean, professional. Quietly confident and direct, with precise language and no decorative product theater. The Tokenboard mark is a plain dial: a quiet ring with a three-quarter arc.

## Anti-references

- SaaS dashboards, analytics portals, and oversized metric cards
- Electron or web-shaped controls that feel foreign on macOS
- Opaque telemetry, undisclosed network access, or background activity the user did not request
- Language that presents API-equivalent estimates as an actual bill, or focus estimates as hours worked
- Gamification, streak pressure, rewards, ornamental motion, mascots, and color used without meaning

## Design Principles

1. Earn the glance: one compact, trustworthy value in the menu bar; the whole day one click away.
2. One surface: the popover is the product. Durable preferences live in a native ⚙︎ menu, not a settings window.
3. Make local behavior inspectable: source selection, import, pricing, recovery, and public Discord sharing actions are explicit and name their effects.
4. Use the platform: standard AppKit and SwiftUI controls, native menus, shortcuts, focus behavior, and system appearance.
5. Separate fact from estimate: exact token totals, estimated focus, API-equivalent estimates, and unpriced quantities stay visibly distinct.
6. Stay quiet at rest: refresh from local events and user actions, with no decorative timers, broad high-frequency polling, or hidden helpers.

## Primary Surfaces

- **Menu bar:** the dial, filling up as today's focus nears the daily limit, and one value — today's estimated focus (default), tokens, or API equivalent.
- **Popover:** one local day, chosen with `‹ ›` or the bars of This week: the answer first, then a row per topic that opens its page. See [DESIGN.md](DESIGN.md).
- **⚙︎ menu:** Menu Bar Shows, Headline, Tokens, Currency, Pricing, Online Checks, Log Folders, Workload, Notifications, Launch at Login, Share Activity on Discord, About, Quit; Database Recovery… appears only when the ledger needs it.
- **Onboarding window:** the tools found on this computer, switched on, the online check choice, and Show My Day, which allows reading them.
- **Database Recovery window:** shown only when the local ledger cannot be opened safely.

## Discord Activity

- Off by default. The first enable shows the exact preview and the disclosure in a native alert; Cancel leaves it off. Consent is versioned (currently 4) and renewed whenever the disclosure changes.
- Publish one narrow daily summary: `Playing Tokenboard`, `Focused 5h 40m today`, `46 tasks, 413M tokens`, the Tokenboard dial filled to that focus time (a full ring is eight hours), and one static `View on GitHub` action. Never include provider, model, project, path, conversation, cost, timestamps, party data, or secrets.
- Connect only to the running desktop client's documented local IPC socket. Retry when Discord launches or the Mac wakes; update after local refreshes and calendar changes; clear on disable or clean shutdown.

## Online Checks

- Read exactly two public files from the project's GitHub: the model price list and the newest version number. Publishing a new price list on `main` is the only remote update there is.
- Ask before the first request, with the exact effect, and again whenever what is requested or sent changes. Each check can be turned off; with both off the app is offline.
- Send nothing about the user or their usage. Never download or install an app update; only say that there is one.
- Prices a user had researched are never thrown away: the newer list decides a price for the time it covers, and what only the other has is kept.

## Currency Conversion

### Scope

- Support USD, EUR, JPY, GBP, and CNY initially.
- Keep token pricing and API-equivalent calculations canonically denominated in USD.
- Convert only the final known USD value for display. Do not apply historical daily FX conversion.
- Persist one preferred display currency locally. Default to USD so existing behavior is unchanged.
- Use the installed exchange-rate snapshot until a price list with another one is installed, from the online check or from the user. Do not expire rates automatically or fetch them from anywhere else.

### Pricing Candidate

- One atomic pricing candidate contains the historical model-price ledger, model aliases, and one recent FX snapshot.
- The catalog-only agent prompt may use only Tokenboard's repository catalog, including the FX data published there.
- The official-sites agent prompt may research OpenAI and Anthropic model pricing plus official European Central Bank reference rates.
- Each FX snapshot records USD as its base, USD exactly equal to 1, positive decimal units per USD, an effective date, a verification date, and provenance.
- When ECB data is quoted against EUR, derive all USD cross-rates from one same-dated ECB snapshot. Never combine rates from different dates.
- Catalog schema version 2 carries FX data. Version 1 catalogs remain valid and provide USD-only display.
- Applying a candidate updates model pricing and FX data together. Any invalid model rate or FX field rejects the complete candidate and leaves active data unchanged.
- Retain every approved candidate as an immutable import record. Build the current pricing and FX view as a normalized projection; never rewrite the provenance payload that was approved.
- Treat an explicit zero model rate as known-free coverage that contributes $0. Treat only a missing applicable rate as unpriced.

### Pricing and Currency Menus

- The ⚙︎ menu's Currency submenu lists USD, EUR, JPY, GBP, and CNY. A currency with no approved rate stays visible but disabled; never estimate or silently substitute another rate.
- The Pricing submenu shows the active catalog status, lists unpriced models, and offers Copy Pricing Update Prompt.

### Storage and Formatting

- Add FX storage through a forward-only SQLite migration. Retain prior approved snapshots and complete approved import payloads for auditability, while display conversion uses the latest approved normalized snapshot.
- Use Decimal for model pricing, FX rates, and conversion. Do not use binary floating point for monetary calculations.
- Format USD, EUR, GBP, and CNY with two fractional digits and JPY with none.
- Preserve the approximation marker for every API-equivalent value in any currency.
- The app does no pricing research. It reads the published list (see Online Checks); agents perform any explicitly requested research and write only the local candidate file. Both pass the same validation.

### Verification

- Test schema version 1 compatibility and version 2 FX validation.
- Test the SQLite migration and preservation of prior snapshots.
- Test Decimal conversion, currency-specific fraction digits, and missing-rate behavior.
- Test both agent prompt source policies, including the ECB restriction for official FX research.
- Test candidate preview, atomic apply, rejection, rollback, and relaunch persistence for model and FX data together.
- Test the Currency menu state and menu-bar presentation for every supported currency.

## Accessibility & Inclusion

Use native macOS semantics and keyboard behavior, provide clear VoiceOver labels for status and actions, never encode warning or selection state by color alone, respect increased-contrast and reduced-motion settings, and keep privacy and error copy understandable without technical background.
