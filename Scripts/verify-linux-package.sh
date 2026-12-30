#!/bin/bash
# Starts an installed Linux app in an empty home, as at login, and checks what it costs while nothing happens and that
# it ends when asked. The user's own logs, settings and ledger are never touched.
set -euo pipefail

app=${1:?usage: Scripts/verify-linux-package.sh /usr/bin/tokenboard-app}
settle_seconds=${TOKENBOARD_RESOURCE_SETTLE_SECONDS:-10}
sample_seconds=${TOKENBOARD_RESOURCE_SAMPLE_SECONDS:-30}
max_cpu_percent=${TOKENBOARD_RESOURCE_MAX_CPU_PERCENT:-1}
max_private_kb=${TOKENBOARD_RESOURCE_MAX_PRIVATE_KB:-40960}
max_growth_kb=${TOKENBOARD_RESOURCE_MAX_GROWTH_KB:-4096}
max_threads=${TOKENBOARD_RESOURCE_MAX_THREADS:-24}

if [[ -z ${TOKENBOARD_PROBE:-} ]]; then
  probe=$(mktemp -d)
  trap 'rm -rf -- "$probe"' EXIT
  mkdir -m 700 "$probe/run"
  env -i PATH="$PATH" LC_ALL=C.UTF-8 HOME="$probe" XDG_RUNTIME_DIR="$probe/run" TOKENBOARD_PROBE=1 \
    TOKENBOARD_RESOURCE_SETTLE_SECONDS="$settle_seconds" TOKENBOARD_RESOURCE_SAMPLE_SECONDS="$sample_seconds" \
    TOKENBOARD_RESOURCE_MAX_CPU_PERCENT="$max_cpu_percent" TOKENBOARD_RESOURCE_MAX_PRIVATE_KB="$max_private_kb" \
    TOKENBOARD_RESOURCE_MAX_GROWTH_KB="$max_growth_kb" TOKENBOARD_RESOURCE_MAX_THREADS="$max_threads" \
    xvfb-run --auto-servernum dbus-run-session -- "${BASH_SOURCE[0]}" "$app"
  exit
fi

fail() { echo "Linux package check failed: $1" >&2; cat "$HOME/app.log" >&2; exit 1; }
ticks() { awk '{ sub(/.*\) /, ""); print $12 + $13 }' "/proc/$pid/stat"; }
private_kb() { awk '/^RssAnon/ { print $2 }' "/proc/$pid/status"; }

# Waits, and fails on any program the app starts meanwhile. It goes online only through curl, and before the user was
# asked it has no reason to start anything.
watch() {
  local end=$((SECONDS + $1)) children
  while (( SECONDS < end )); do
    children=$(cat "/proc/$pid/task/"*/children 2>/dev/null) || true
    [[ -z ${children// /} ]] || fail "it started another program: $(ps -o args= -p "${children%% *}" 2>/dev/null || echo "$children")"
    sleep 0.1
  done
}

"$app" --version
"$app" --background > "$HOME/app.log" 2>&1 &
pid=$!
[[ -r /proc/$pid/task/$pid/children ]] || fail "this system does not list the programs an app starts"
watch "$settle_seconds"
kill -0 "$pid" 2>/dev/null || fail "it ended by itself"
[[ -f $HOME/.local/share/tokenboard/ledger.sqlite ]] || fail "it made no ledger"
[[ $(stat -c %a "$HOME/.local/share/tokenboard") == 700 ]] || fail "other users can open its data folder"
# Nothing goes online before the user was asked.
if grep -qE '^ *[0-9]+: ' <(cat "/proc/$pid/net/tcp" "/proc/$pid/net/tcp6" 2>/dev/null) &&
  find "/proc/$pid/fd" -lname 'socket:*' -printf '%l\n' | tr -dc '0-9\n' | sort > "$HOME/open" &&
  awk 'NR > 1 { print $10 }' "/proc/$pid/net/tcp" "/proc/$pid/net/tcp6" | sort | comm -12 - "$HOME/open" | grep -q .; then
  fail "it opened a network connection"
fi

ticks_before=$(ticks) private_before=$(private_kb)
watch "$sample_seconds"
used=$(( $(ticks) - ticks_before )) private_after=$(private_kb)
threads=$(awk '/^Threads/ { print $2 }' "/proc/$pid/status")
percent=$(awk -v used="$used" -v hz="$(getconf CLK_TCK)" -v seconds="$sample_seconds" \
  'BEGIN { printf "%.2f", used / hz / seconds * 100 }')
echo "idle CPU $percent%, private memory $private_after KB (from $private_before), $threads threads"
awk -v p="$percent" -v m="$max_cpu_percent" 'BEGIN { exit !(p <= m) }' || fail "idle CPU is over $max_cpu_percent%"
(( private_after <= max_private_kb )) || fail "private memory is over $max_private_kb KB"
(( private_after - private_before <= max_growth_kb )) || fail "private memory grew by more than $max_growth_kb KB"
(( threads <= max_threads )) || fail "it has more than $max_threads threads"

kill -TERM "$pid"
for _ in {1..50}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid"; fail "it did not end within 5 seconds"; fi
wait "$pid" || fail "it ended with an error"
echo "Linux package check passed"
