# Discord mark

Tokenboard's Rich Presence shows one fixed image: the Tokenboard dial, published in the shared
Discord application under the asset key `tokenboard`.

- `tokenboard-mark-1024.png` — upload this as the `tokenboard` Rich Presence art asset
  (Discord Developer Portal → the Tokenboard application → Rich Presence → Art Assets).
  Discord caches assets, so replacing an existing `tokenboard` image can take a while to appear.
- `tokenboard-mark-128.png` — a small copy for documentation and review.
- `tokenboard-dial-0.png` to `tokenboard-dial-8.png` — the dial filling up, one image per hour of
  focus, full at eight. Discord shows only images uploaded beforehand, so it cannot draw the exact
  value. The scale is a fixed eight hours, not the user's own limit, so the image says nothing that
  the published focus time does not.

## Turning the filling dial on

The app sends the still `tokenboard` image until the nine dial images are uploaded, because Discord
has no image for a key it does not know.

1. Upload all nine under their file names as keys (`tokenboard-dial-0` to `tokenboard-dial-8`).
2. Set `DiscordPresencePresentation.areDialImagesUploaded` to `true`.
3. In `PRIVACY.md`, `PRODUCT.md` and `DESIGN.md`, change the fixed mark to the dial that follows the
   published focus time.

Keep the `tokenboard` image: versions already installed use it.

## Files

These files are not bundled into the app. The consent alert and menu bar glyph draw the same mark
at runtime from `Sources/TokenboardApp/TokenboardMark.swift`, the single source of its geometry.

To regenerate the PNGs (and `Resources/AppIcon.png`) after changing that file, export into a new
empty directory and copy the results over:

```zsh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --product TokenboardApp
mkdir -p .build/mark && "$(swift build --show-bin-path)/TokenboardApp" --export-mark .build/mark
cp .build/mark/tokenboard-mark-*.png .build/mark/tokenboard-dial-*.png Resources/Discord/
cp .build/mark/AppIcon.png Resources/AppIcon.png
```

The export command exists only in debug builds and exits before the app starts: it opens no ledger,
reads no preferences or source folders, and does not connect to Discord.
