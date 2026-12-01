# Discord mark

Tokenboard's Rich Presence shows one fixed image: the Tokenboard dial, published in the shared
Discord application under the asset key `tokenboard`.

- `tokenboard-mark-1024.png` — upload this as the `tokenboard` Rich Presence art asset
  (Discord Developer Portal → the Tokenboard application → Rich Presence → Art Assets).
  Discord caches assets, so replacing an existing `tokenboard` image can take a while to appear.
- `tokenboard-mark-128.png` — a small copy for documentation and review.

These files are not bundled into the app. The consent alert and menu bar glyph draw the same mark
at runtime from `Sources/TokenboardApp/TokenboardMark.swift`, the single source of its geometry.

To regenerate the PNGs (and `Resources/AppIcon.png`) after changing that file, export into a new
empty directory and copy the results over:

```zsh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --product TokenboardApp
mkdir -p .build/mark && "$(swift build --show-bin-path)/TokenboardApp" --export-mark .build/mark
cp .build/mark/tokenboard-mark-*.png Resources/Discord/
cp .build/mark/AppIcon.png Resources/AppIcon.png
```

The export command exists only in debug builds and exits before the app starts: it opens no ledger,
reads no preferences or source folders, and does not connect to Discord.
