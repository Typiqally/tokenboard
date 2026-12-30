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

**Full changelog:** https://github.com/Typiqally/tokenboard/compare/v0.11.0...v0.12.0
