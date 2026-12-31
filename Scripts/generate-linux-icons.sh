#!/bin/bash
# Draws the Linux icons into Resources/Linux/icons: the tray's dial in 25 steps, its warning sign, and the app's own
# icon. The geometry is that of TokenboardMark, which draws them on macOS. Run again after changing either. The window's
# icons are in LookIcon, which Linux and Windows share.
#
# Symbolic icons are filled shapes, never strokes: desktops recolour them by their fill.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output="${1:-$root/Resources/Linux/icons}"
status="$output/hicolor/scalable/status"
apps="$output/hicolor/scalable/apps"
steps=24
mkdir -p "$status" "$apps"

# dial CENTRE_X CENTRE_Y RADIUS LINE_WIDTH STEP: the arc's outline with round ends, clockwise from twelve o'clock.
arc() {
  awk -v cx="$1" -v cy="$2" -v r="$3" -v w="$4" -v step="$5" -v steps="$steps" 'BEGIN {
    pi = atan2(0, -1); outer = r + w / 2; inner = r - w / 2; cap = w / 2
    # The round ends reach past the arc, so a nearly full dial stops short of closing.
    limit = 2 * pi - 3 * cap / r; sweep = 2 * pi * step / steps; if (sweep > limit) sweep = limit
    large = sweep > pi ? 1 : 0; s = sin(sweep); c = cos(sweep)
    printf "M%.3f %.3fA%.3f %.3f 0 %d 1 %.3f %.3fA%.3f %.3f 0 0 1 %.3f %.3fA%.3f %.3f 0 %d 0 %.3f %.3fA%.3f %.3f 0 0 1 %.3f %.3fZ",
      cx, cy - outer, outer, outer, large, cx + outer * s, cy - outer * c,
      cap, cap, cx + inner * s, cy - inner * c, inner, inner, large, cx, cy - inner, cap, cap, cx, cy - outer
  }'
}

ring() {
  awk -v cx="$1" -v cy="$2" -v r="$3" -v w="$4" 'BEGIN {
    for (i = 0; i < 2; i++) { q = i ? r - w / 2 : r + w / 2
      printf "M%.3f %.3fA%.3f %.3f 0 1 %d %.3f %.3fA%.3f %.3f 0 1 %d %.3f %.3fZ",
        cx, cy - q, q, q, 1 - i, cx, cy + q, q, q, 1 - i, cx, cy - q }
  }'
}

# KDE recolours what has this class, GNOME every shape.
symbolic() {
  printf '%s\n' '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">' \
    '<style id="current-color-scheme" type="text/css">.ColorScheme-Text { color: #2e3436; }</style>' \
    "$1" '</svg>'
}

shape() { printf '<path class="ColorScheme-Text" fill="currentColor" %sd="%s"/>' "$1" "$2"; }

track="$(ring 8 8 6.5 2.2)"
for ((step = 0; step <= steps; step++)); do
  case $step in
    0) drawing="$(shape 'opacity="0.35" ' "$track")" ;;
    "$steps") drawing="$(shape '' "$track")" ;;
    *) drawing="$(shape 'opacity="0.35" ' "$track")$(shape '' "$(arc 8 8 6.5 2.2 "$step")")" ;;
  esac
  symbolic "$drawing" > "$status/$(printf 'tokenboard-dial-%02d-symbolic.svg' "$step")"
done

symbolic "$(shape 'fill-rule="evenodd" ' \
  'M8 1.2Q8.9 1.2 9.35 2L15.3 12.6Q16.1 14.4 14.2 14.6H1.8Q-.1 14.4.7 12.6L6.65 2Q7.1 1.2 8 1.2ZM7 5.4V9.8H9V5.4ZM7 11.1V13H9V11.1Z')" \
  > "$status/tokenboard-unavailable-symbolic.svg"

cat > "$apps/com.tokenboard.Tokenboard.svg" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 64 64">
<rect x="3" y="3" width="58" height="58" rx="13" fill="#f4f3ef"/>
<path fill="#1d1f24" opacity="0.18" d="$(ring 32 32 16 5.6)"/>
<path fill="#1d1f24" d="$(arc 32 32 16 5.6 18)"/>
</svg>
SVG
