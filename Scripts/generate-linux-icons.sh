#!/bin/bash
# Draws the Linux icons into Resources/Linux/icons: the tray's dial in 25 steps, its warning sign, the window's gear,
# checklist and clock, which look like the ones on macOS, and the app's own icon. The geometry is that of TokenboardMark, which draws them on macOS. Run again after changing either.
#
# Symbolic icons are filled shapes, never strokes: desktops recolour them by their fill.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output="${1:-$root/Resources/Linux/icons}"
status="$output/hicolor/scalable/status"
apps="$output/hicolor/scalable/apps"
actions="$output/hicolor/scalable/actions"
steps=24
mkdir -p "$status" "$apps" "$actions"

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

# Eight round teeth on a ring, around a smaller one.
teeth="$(awk 'BEGIN {
  pi = atan2(0, -1); half = 1.15; inner = 5; outer = 7.5
  for (i = 0; i < 8; i++) { a = i * pi / 4; s = sin(a); c = cos(a)
    printf "M%.3f %.3fL%.3f %.3fA%.3f %.3f 0 0 1 %.3f %.3fL%.3f %.3fZ",
      8 + inner * s - half * c, 8 - inner * c - half * s, 8 + (outer - half) * s - half * c, 8 - (outer - half) * c - half * s,
      half, half, 8 + (outer - half) * s + half * c, 8 - (outer - half) * c + half * s,
      8 + inner * s + half * c, 8 - inner * c + half * s }
}')"
symbolic "$(shape '' "$teeth")$(shape '' "$(ring 8 8 4.9 1.5)")$(shape '' "$(ring 8 8 1.9 1.3)")" \
  > "$actions/tokenboard-settings-symbolic.svg"

check="M1.47 4.53L3.2 6.26L6.03 3.43L4.97 2.37L3.2 4.14L2.53 3.47Z"
item="M8.5 3.75H14A.75 .75 0 0 1 14 5.25H8.5A.75 .75 0 0 1 8.5 3.75Z"
symbolic "$(shape '' "$check$item")$(shape 'transform="translate(0 6.5)" ' "$check$item")" \
  > "$actions/tokenboard-checklist-symbolic.svg"

symbolic "$(shape '' "$(ring 8 8 6.25 1.5)")$(shape '' \
  'M8 3.75A.75 .75 0 0 1 8.75 4.5V8A.75 .75 0 0 1 8 8.75H5A.75 .75 0 0 1 5 7.25H7.25V4.5A.75 .75 0 0 1 8 3.75Z')" \
  > "$actions/tokenboard-clock-symbolic.svg"

cat > "$apps/com.tokenboard.Tokenboard.svg" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 64 64">
<rect x="3" y="3" width="58" height="58" rx="13" fill="#f4f3ef"/>
<path fill="#1d1f24" opacity="0.18" d="$(ring 32 32 16 5.6)"/>
<path fill="#1d1f24" d="$(arc 32 32 16 5.6 18)"/>
</svg>
SVG
