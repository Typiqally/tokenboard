#!/bin/bash
# Runs every test on Linux, with a virtual screen for the window. With arguments, it is `swift test` with a screen.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export LC_ALL=C.UTF-8 GSK_RENDERER=cairo

# The numbers keep two screens that start at the same moment apart.
on_screen() {
  local number=$1
  shift
  xvfb-run --auto-servernum --server-num="$number" --server-args="-screen 0 1400x1600x24" "$@"
}

if (( $# > 0 )); then
  on_screen 99 swift test "$@"
  exit
fi

swift build --build-tests
window_log=$(mktemp)
trap 'rm -f -- "$window_log"' EXIT
# Windows on one screen take the focus from each other, so theirs run one by one on a screen of their own, beside the
# rest. Nothing is built any more, so the two need not wait for each other's lock.
on_screen 150 swift test --skip-build --ignore-lock --filter WindowTests > "$window_log" 2>&1 &
window_tests=$!
status=0
on_screen 99 swift test --skip-build --ignore-lock --parallel --skip WindowTests || status=$?
wait "$window_tests" || status=$?
cat "$window_log"
exit "$status"
