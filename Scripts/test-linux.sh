#!/bin/bash
# Runs every test on Linux, with a virtual screen for the window. Arguments go to `swift test`.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export LC_ALL=C.UTF-8 GSK_RENDERER=cairo
exec xvfb-run --auto-servernum --server-args="-screen 0 1400x1600x24" swift test "$@"
