# Discord mark

Tokenboard's Rich Presence shows the Tokenboard dial, filled to today's published focus time. The
images are uploaded to the shared Discord application (Discord Developer Portal → the Tokenboard
application → Rich Presence → Art Assets), each under its file name without `.png` as the key.

- `tokenboard-mark-1024.png` — uploaded as `tokenboard`, the still mark. Versions up to 0.11.0 send
  it, so keep it there.
- `tokenboard-mark-128.png` — a small copy for documentation and review.
- `tokenboard-dial-00.png` to `tokenboard-dial-32.png` — the dial filling up, one image per quarter
  hour of focus, full at eight hours. The two before full look the same, because the round ends need
  room and only a full dial is a closed ring. Discord shows only images uploaded beforehand, so it
  cannot draw the exact value. The scale is a fixed eight hours, not the user's own limit, so the
  image says nothing that the published focus time does not.

## Replacing the dial images

The app sends keys Discord must already know, so upload before releasing. Saved keys cannot be
renamed, and Discord caches images, so a changed image can take a while to appear. To change the
number of steps or the drawing, upload under new keys: installed versions keep using the old ones.

Save about five images at a time and reload the page in between. A larger save is rate limited
halfway, and saving again can then upload some images twice. One application holds at most 300.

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
