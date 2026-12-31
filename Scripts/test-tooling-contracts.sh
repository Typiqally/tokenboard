#!/bin/zsh
set -euo pipefail

script_dir=${0:A:h}
repository_root=${script_dir:h}
test_root=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/tokenboard-tooling-tests.XXXXXX")
trap '/bin/rm -rf -- "$test_root"' EXIT

fail() {
  print -u2 "tooling contract failed: $1"
  exit 1
}

expect_status() {
  local expected=$1
  shift
  set +e
  "$@" >"$test_root/stdout" 2>"$test_root/stderr"
  local observed=$?
  set -e
  [[ $observed -eq $expected ]] || fail "expected status $expected, got $observed for $*"
}

if /usr/bin/grep -R -q -- '--clobber' \
  "$repository_root/Scripts/package-release.sh" \
  "$repository_root/.github/workflows/release.yml"; then
  fail "release tooling permits mutable artifact replacement"
fi
release_checkout_count=$(/usr/bin/grep -c -- 'uses: actions/checkout@v7' \
  "$repository_root/.github/workflows/release.yml")
if (( release_checkout_count < 2 )); then
  fail "release publish job cannot verify its tag without a checkout"
fi

# A release has the files of every system, or it is not published.
release_files="$test_root/release-files"
/bin/mkdir "$release_files"
for file in Tokenboard-1.2.3.zip tokenboard_1.2.3_{amd64,arm64}.deb tokenboard-1.2.3-linux-{amd64,arm64}.tar.gz \
  Tokenboard-1.2.3-windows-x64-setup.exe; do
  print -r -- "$file" > "$release_files/$file"
  (cd "$release_files" && /usr/bin/shasum -a 256 "$file" > "$file.sha256")
done
verify_release_files="$repository_root/Scripts/verify-release-files.sh"
expect_status 0 "$verify_release_files" 1.2.3 "$release_files"
expect_status 64 "$verify_release_files" v1.2.3 "$release_files"
expect_status 65 "$verify_release_files" 1.2.4 "$release_files"
print extra > "$release_files/extra"
expect_status 65 "$verify_release_files" 1.2.3 "$release_files"
/bin/rm "$release_files/extra"
print changed >> "$release_files/tokenboard_1.2.3_arm64.deb"
expect_status 65 "$verify_release_files" 1.2.3 "$release_files"
/bin/cp "$release_files/Tokenboard-1.2.3.zip.sha256" "$release_files/tokenboard_1.2.3_arm64.deb.sha256"
expect_status 65 "$verify_release_files" 1.2.3 "$release_files"
/bin/rm "$release_files"/tokenboard_1.2.3_arm64.deb*
expect_status 65 "$verify_release_files" 1.2.3 "$release_files"

runtime_gate="$repository_root/Scripts/verify-runtime-resources.sh"
/usr/bin/grep -q -- 'CFFIXED_USER_HOME=' "$runtime_gate" \
  || fail "runtime resource gate does not isolate Application Support from the real user home"
/usr/bin/grep -q -- 'ResourceGate.$probe_suffix' "$runtime_gate" \
  || fail "runtime resource gate reuses a persistent preferences identity"
/usr/bin/grep -q -- 'defaults delete "$probe_identifier"' "$runtime_gate" \
  || fail "runtime resource gate does not remove its isolated preferences"
for isolated_default in \
  'sourceBookmark.claude_code' \
  'sourceBookmark.codex' \
  'historicalImportApproved' \
  'discordPresenceEnabled'; do
  /usr/bin/grep -q -- "-$isolated_default" "$runtime_gate" \
    || fail "runtime resource gate inherits $isolated_default from its test container"
done

# What Tokenboard reads from the internet goes through one file with fixed addresses on GitHub. This catches the usual
# ways to go online; a review has to catch the unusual ones.
online_client="Sources/TokenboardApp/Online/GitHubClient.swift"
network_files=$(cd "$repository_root" && /usr/bin/grep -rlE \
  'URLSession|URLRequest|URLConnection|NWConnection|NWListener|NWPathMonitor|import (Network|WebKit|CFNetwork|FoundationNetworking)|CFSocket|CFHTTP|CFStream|AsyncImage|\.resourceBytes|AF_INET|sockaddr_in|getaddrinfo|gethostbyname' \
  Sources | /usr/bin/sort)
[[ "$network_files" == "$online_client" ]] \
  || fail "network APIs are used outside $online_client: $network_files"
# On Linux and Windows the system's curl makes the same two requests, from one file each.
linux_online_client="Sources/TokenboardLinuxSystem/GitHubChecks.swift"
windows_online_client="Sources/TokenboardAppLogic/Online/CurlChecks.swift"
windows_curl="Sources/TokenboardWindowsSystem/SystemCurl.swift"
curl_files=$(cd "$repository_root" && /usr/bin/grep -rlE \
    'bin/(curl|wget)|curl\.exe|"(curl|wget)"|g_socket_|soup_|g_network_|WinHttp|InternetOpen|WSASocket|URLDownload' Sources \
  | /usr/bin/sort)
[[ "$curl_files" == "$linux_online_client
$windows_curl" ]] \
  || fail "Linux or Windows goes online outside its one client: $curl_files"
# These read a web address as readily as a file; each use is known to be given a file.
content_reads=$(cd "$repository_root" && /usr/bin/grep -rnoE '(Data|String|Array|Dictionary)\(contentsOf: *[A-Za-z.]+' Sources \
  | /usr/bin/sed -E 's/:[0-9]+:/:/' | /usr/bin/sort)
[[ "$content_reads" == "Sources/TokenboardAppLogic/Model/AppServices.swift:Data(contentsOf: bundledCatalog
Sources/TokenboardCLI/TodayCommand.swift:Data(contentsOf: catalogURL
Sources/TokenboardLinuxSystem/AutostartEntry.swift:String(contentsOf: file" ]] \
  || fail "a new contentsOf: read could go online; check that it reads a file and add it here: $content_reads"
online_addresses=$(/usr/bin/grep -ohE 'https?://[^"]+' \
  "$repository_root/$online_client" \
  "$repository_root/$linux_online_client" \
  "$repository_root/$windows_online_client" \
  "$repository_root/$windows_curl" \
  "$repository_root/Sources/TokenboardAppLogic/Online/PublishedRelease.swift" \
  "$repository_root/Sources/TokenboardCore/Pricing/PublishedPricingCatalog.swift" | /usr/bin/sort -u)
[[ "$online_addresses" == 'https://api.github.com/repos/Typiqally/tokenboard/releases/latest
https://github.com/Typiqally/tokenboard/releases/tag/v\(version)
https://raw.githubusercontent.com/Typiqally/tokenboard/main/Resources/tokenboard-pricing.json' ]] \
  || fail "online checks name an unexpected address: $online_addresses"
# The gate runs a fresh install, whose notice is unanswered: it must stay offline by itself.
if /usr/bin/grep -q -- '-onlineChecks' "$runtime_gate"; then
  fail "runtime resource gate must prove that a fresh install stays offline, not switch the checks off"
fi
if (( $(/usr/bin/grep -c -- '^ *require_no_network_socket$' "$runtime_gate") < 2 )); then
  fail "runtime resource gate must look for sockets from launch on, not only at the end"
fi

generated_icons="$test_root/linux-icons"
"$repository_root/Scripts/generate-linux-icons.sh" "$generated_icons"
/usr/bin/diff -r "$generated_icons" "$repository_root/Resources/Linux/icons" >/dev/null \
  || fail "the Linux icons differ from what Scripts/generate-linux-icons.sh draws"
expect_status 64 "$repository_root/Scripts/package-linux.sh" not-a-version
expect_status 65 "$repository_root/Scripts/package-linux.sh" 0.0.1 "$test_root/linux-package"

# An idle app that macOS squeezes for other programs must pass, and a leak must fail, also when it starts after a dip
# or is compressed so that resident memory falls. Columns: CPU percent, resident KiB, footprint bytes.
expect_idle_samples() {
  local expected_status=$1
  print -rl -- "${@:2}" > "$test_root/idle-samples"
  expect_status "$expected_status" /usr/bin/awk -v maximum_average_cpu=1.0 -v maximum_sample_cpu=5.0 \
    -v maximum_rss=262144 -v maximum_growth=32768 \
    -f "$repository_root/Scripts/summarize-idle-samples.awk" "$test_root/idle-samples"
}
expect_idle_samples 0 '0.0 108720 37000000' '0.3 77984 36000000' '0.0 36160 33000000' '0.0 38512 33000000'
expect_idle_samples 1 '0.0 108720 37000000' '0.0 108720 55000000' '0.0 108720 75000000'
expect_idle_samples 1 '0.0 108720 60000000' '0.0 77984 30000000' '0.0 77984 65000000'
expect_idle_samples 1 '0.0 108720 37000000' '0.0 60000 75000000'
expect_idle_samples 1 '0.0 262145 37000000'
expect_idle_samples 1 '5.1 108720 37000000' '0.0 108720 37000000' '0.0 108720 37000000' '0.0 108720 37000000' \
  '0.0 108720 37000000' '0.0 108720 37000000'
expect_idle_samples 1 '1.5 108720 37000000'
expect_idle_samples 2 '0.0 108720'
expect_idle_samples 2 ''

benchmark_gate="$repository_root/Scripts/benchmark-import.sh"
/usr/bin/grep -q -- 'xcrun xctest' "$benchmark_gate" \
  || fail "import benchmark includes SwiftPM orchestration in its timed interval"
if /usr/bin/grep -q -- 'swift test --skip-build' "$benchmark_gate"; then
  fail "import benchmark includes SwiftPM orchestration in its timed interval"
fi

# The gate measures the importer's own work: a busy machine must not fail it, and real extra work must. A stand-in for
# the benchmark uses a known amount of processor time, so this needs no build and holds on any machine.
stub_root="$test_root/benchmark-stub"
/bin/mkdir -p "$stub_root/bin" "$stub_root/developer/usr/bin" "$stub_root/products/TokenboardCoreTests.xctest"
/bin/cat > "$stub_root/bin/swift" <<'STUB'
#!/bin/zsh
if [[ "$*" == "build --show-bin-path" ]]; then print -r -- "$STUB_ROOT/products"; fi
STUB
/bin/cat > "$stub_root/developer/usr/bin/xcrun" <<'STUB'
#!/bin/zsh
print run >> "$STUB_ROOT/runs"
run_count=$(/usr/bin/wc -l < "$STUB_ROOT/runs")
print "Executed $STUB_TESTS_RUN test, with 0 failures (0 unexpected)"
if (( run_count <= STUB_WAITING_RUNS )); then exec /bin/sleep 1; fi
if (( run_count <= STUB_WORKING_RUNS )); then exec /usr/bin/perl -e '1 while (times)[0] < 1'; fi
STUB
/bin/chmod 0700 "$stub_root/bin/swift" "$stub_root/developer/usr/bin/xcrun"
expect_benchmark() {
  local expected_status=$1 expected_runs=$2
  shift 2
  /bin/rm -f -- "$stub_root/runs"
  expect_status "$expected_status" /usr/bin/env \
    PATH="$stub_root/bin:$PATH" DEVELOPER_DIR="$stub_root/developer" STUB_ROOT="$stub_root" \
    STUB_WAITING_RUNS=0 STUB_WORKING_RUNS=0 STUB_TESTS_RUN=1 TOKENBOARD_BENCHMARK_MAX_CPU_SECONDS=0.5 "$@" "$benchmark_gate"
  local observed_runs=$(( $(/usr/bin/wc -l < "$stub_root/runs") ))
  (( observed_runs == expected_runs )) \
    || fail "import benchmark ran $observed_runs times instead of $expected_runs for $*"
}
expect_benchmark 0 1 STUB_WAITING_RUNS=1
expect_benchmark 0 2 STUB_WORKING_RUNS=1
expect_benchmark 1 3 STUB_WORKING_RUNS=3
/usr/bin/grep -q -- 'exceeded 0.5s CPU in every run' "$test_root/stderr" \
  || fail "import benchmark failed without naming the exceeded limit"
expect_benchmark 1 1 TOKENBOARD_BENCHMARK_MAX_RSS_BYTES=1
/usr/bin/grep -q -- 'exceeded 1 bytes RSS' "$test_root/stderr" \
  || fail "import benchmark no longer enforces its memory limit"
expect_benchmark 65 1 STUB_TESTS_RUN=0

# A push to a branch with a pull request must not test the same change twice, and a newer push replaces the older run.
# A run on main is never replaced: its group is its own.
ci_workflow="$repository_root/.github/workflows/ci.yml"
ci_rules=$(/usr/bin/sed -n '/^on:/,/^permissions:/{/^ *#/d;/^$/d;p;}' "$ci_workflow")
[[ "$ci_rules" == 'on:
  push:
    branches: [main]
  pull_request:
concurrency:
  group: ci-${{ github.event.pull_request.number || github.run_id }}
  cancel-in-progress: true
permissions:' ]] || fail "CI no longer runs once per change: $ci_rules"

claude_root="$test_root/claude"
codex_root="$test_root/codex"
ledger_path="$test_root/ledger.sqlite"
/bin/mkdir -p "$claude_root" "$codex_root"
/bin/chmod 0700 "$claude_root" "$codex_root"

codex_log="$codex_root/session.jsonl"
print -r -- '{"type":"session_meta","payload":{"id":"synthetic-session"}}' > "$codex_log"
print -r -- '{"type":"turn_context","payload":{"model":"gpt-test"}}' >> "$codex_log"
print -r -- '{"type":"event_msg","timestamp":"2026-08-26T12:00:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":10,"cached_input_tokens":2,"cache_write_input_tokens":1,"output_tokens":3,"reasoning_output_tokens":0,"total_tokens":13}}}}' >> "$codex_log"
/bin/chmod 0600 "$codex_log"

/usr/bin/sqlite3 "$ledger_path" <<'SQL'
CREATE TABLE daily_usage (
  provider TEXT NOT NULL,
  observed_model_id TEXT NOT NULL,
  metric TEXT NOT NULL,
  aggregation TEXT NOT NULL,
  quantity INTEGER NOT NULL
);
INSERT INTO daily_usage VALUES ('codex', 'gpt-test', 'input_uncached', 'additive', 7);
INSERT INTO daily_usage VALUES ('codex', 'gpt-test', 'input_cache_read', 'additive', 2);
INSERT INTO daily_usage VALUES ('codex', 'gpt-test', 'input_cache_write', 'additive', 1);
INSERT INTO daily_usage VALUES ('codex', 'gpt-test', 'output', 'additive', 3);
SQL
/bin/chmod 0600 "$ledger_path"

source_hash_before=$(/usr/bin/shasum -a 256 "$codex_log" | /usr/bin/awk '{print $1}')
ledger_hash_before=$(/usr/bin/shasum -a 256 "$ledger_path" | /usr/bin/awk '{print $1}')
TOKENBOARD_CLAUDE_AUDIT_ROOT="$claude_root" \
TOKENBOARD_CODEX_AUDIT_ROOT="$codex_root" \
TOKENBOARD_LEDGER_AUDIT_PATH="$ledger_path" \
  "$repository_root/Scripts/audit-local-usage.sh" >"$test_root/audit-clean"
/usr/bin/grep -q 'No differences found' "$test_root/audit-clean" \
  || fail "matching synthetic audit did not report success"
[[ "$source_hash_before" == $(/usr/bin/shasum -a 256 "$codex_log" | /usr/bin/awk '{print $1}') ]] \
  || fail "audit modified a source log"
[[ "$ledger_hash_before" == $(/usr/bin/shasum -a 256 "$ledger_path" | /usr/bin/awk '{print $1}') ]] \
  || fail "audit modified the ledger"

expect_status 64 /usr/bin/env \
  -u TOKENBOARD_CLAUDE_AUDIT_ROOT \
  -u TOKENBOARD_CODEX_AUDIT_ROOT \
  -u TOKENBOARD_LEDGER_AUDIT_PATH \
  "$repository_root/Scripts/audit-local-usage.sh"
/usr/bin/grep -q 'set TOKENBOARD_CLAUDE_AUDIT_ROOT' "$test_root/stderr" \
  || fail "missing-input audit refusal was not actionable"

unsafe_log="$claude_root/unsafe.jsonl"
print -r -- '{"type":"assistant","sessionId":"synthetic-session","requestId":"synthetic-request","timestamp":"2026-08-26T12:00:00Z","message":{"id":"synthetic-message","model":"unsafe/model","usage":{"input_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}' > "$unsafe_log"
/bin/chmod 0600 "$unsafe_log"
expect_status 65 /usr/bin/env \
  TOKENBOARD_CLAUDE_AUDIT_ROOT="$claude_root" \
  TOKENBOARD_CODEX_AUDIT_ROOT="$codex_root" \
  TOKENBOARD_LEDGER_AUDIT_PATH="$ledger_path" \
  "$repository_root/Scripts/audit-local-usage.sh"
/usr/bin/grep -q 'Unsupported or unsafe model identifier' "$test_root/stderr" \
  || fail "unsafe-model audit refusal was not generic"
if /usr/bin/grep -R -q 'unsafe/model' "$test_root/stdout" "$test_root/stderr"; then
  fail "unsafe model identifier leaked into audit output"
fi

probe="$repository_root/Scripts/probe-log-structure.sh"
probe_claude_root="$test_root/probe-claude"
probe_codex_root="$test_root/probe-codex"
/bin/mkdir -p "$probe_claude_root/project/sentinel-session/subagents" "$probe_codex_root"
/bin/chmod -R 0700 "$probe_claude_root" "$probe_codex_root"
probe_claude_log="$probe_claude_root/project/sentinel-session.jsonl"
probe_subagent_log="$probe_claude_root/project/sentinel-session/subagents/agent-a.jsonl"
probe_codex_log="$probe_codex_root/rollout.jsonl"
print -r -- '{"type":"user","sessionId":"sentinel-session","message":{"content":"SENTINEL_PROMPT"}}' > "$probe_claude_log"
print -r -- '{"type":"assistant","sessionId":"sentinel-session","requestId":"sentinel-request","message":{"id":"sentinel-message","model":"sentinel-model","content":[{"type":"text","text":"SENTINEL_RESPONSE"}],"usage":{"input_tokens":1,"output_tokens":1}}}' >> "$probe_claude_log"
print -r -- '{"type":"assistant","sessionId":"sentinel-session","requestId":"sentinel-request","message":{"id":"sentinel-message","model":"sentinel-model","content":[{"type":"tool_use","id":"sentinel-tool","name":"Edit","input":{"file_path":"/SENTINEL_PATH"}}],"usage":{"input_tokens":1,"output_tokens":1}}}' >> "$probe_claude_log"
print -r -- '{"type":"user","sessionId":"sentinel-session","message":{"content":[{"type":"tool_result","tool_use_id":"sentinel-tool","content":"SENTINEL_OUTPUT"}]},"toolUseResult":{"filePath":"/SENTINEL_PATH","structuredPatch":[{"lines":["+SENTINEL_ADDED","-SENTINEL_REMOVED"]}]}}' >> "$probe_claude_log"
print -r -- '{"type":"user","sessionId":"sentinel-session","origin":{"kind":"task-notification"},"message":{"content":"SENTINEL_NOTIFICATION"}}' >> "$probe_claude_log"
print -r -- '{"type":"user","isSidechain":true,"agentId":"sentinel-agent","sessionId":"sentinel-session","message":{"content":"SENTINEL_SUBAGENT_PROMPT"}}' > "$probe_subagent_log"
print -r -- '{"type":"session_meta","payload":{"id":"sentinel-codex-session","source":"cli","cli_version":"0.99.0","cwd":"/SENTINEL_CWD"}}' > "$probe_codex_log"
print -r -- '{"type":"turn_context","payload":{"model":"sentinel-codex-model"}}' >> "$probe_codex_log"
print -r -- '{"type":"event_msg","payload":{"type":"task_started","turn_id":"sentinel-turn"}}' >> "$probe_codex_log"
print -r -- '{"type":"event_msg","timestamp":"2026-08-26T12:00:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1,"cached_input_tokens":0,"output_tokens":1,"total_tokens":2}}}}' >> "$probe_codex_log"
/bin/chmod 0600 "$probe_claude_log" "$probe_subagent_log" "$probe_codex_log"

probe_hash_before=$(/bin/cat "$probe_claude_log" "$probe_subagent_log" "$probe_codex_log" \
  | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}')
TOKENBOARD_CLAUDE_PROBE_ROOT="$probe_claude_root" \
TOKENBOARD_CODEX_PROBE_ROOT="$probe_codex_root" \
  "$probe" >"$test_root/probe-report" 2>"$test_root/probe-stderr"
for expected_line in \
  '1  claude.task.counted' \
  '1  claude.tool_use.on_duplicate_usage_line' \
  '1  claude.lines.added' \
  '1  claude.lines.removed' \
  '1  claude.user.origin=task-notification.main' \
  '1  claude.task.prompt' \
  '1  claude.subagent_files_sharing_a_top_level_session_id' \
  '1  codex.task.counted'; do
  /usr/bin/grep -q -- "$expected_line" "$test_root/probe-report" \
    || fail "structure probe did not report $expected_line"
done
if /usr/bin/grep -i -q -E 'sentinel' "$test_root/probe-report" "$test_root/probe-stderr"; then
  fail "structure probe leaked source content or identifiers"
fi
[[ "$probe_hash_before" == $(/bin/cat "$probe_claude_log" "$probe_subagent_log" "$probe_codex_log" \
  | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}') ]] \
  || fail "structure probe modified a source log"

/usr/bin/grep -q -- 'Skipped: 0 files over the per-file limit; sample truncated at limits: no' \
  "$test_root/probe-report" || fail "structure probe did not report an untruncated sample"

# One oversized session file is skipped and reported instead of blocking the whole report.
probe_oversize_log="$probe_claude_root/project/oversized-session.jsonl"
/usr/sbin/mkfile -n 300m "$probe_oversize_log"
/bin/chmod 0600 "$probe_oversize_log"
TOKENBOARD_CLAUDE_PROBE_ROOT="$probe_claude_root" \
  "$probe" >"$test_root/probe-oversize-report" 2>"$test_root/probe-oversize-stderr" \
  || fail "structure probe refused input containing an oversized file"
/usr/bin/grep -q -- 'Skipped: 1 files over the per-file limit' "$test_root/probe-oversize-report" \
  || fail "structure probe did not report the skipped oversized file"
/usr/bin/grep -q -- '1  claude.task.counted' "$test_root/probe-oversize-report" \
  || fail "structure probe dropped files within limits when skipping an oversized one"
/bin/rm -f -- "$probe_oversize_log"

expect_status 64 /usr/bin/env \
  -u TOKENBOARD_CLAUDE_PROBE_ROOT \
  -u TOKENBOARD_CODEX_PROBE_ROOT \
  "$probe"
/usr/bin/grep -q 'set TOKENBOARD_CLAUDE_PROBE_ROOT' "$test_root/stderr" \
  || fail "missing-input probe refusal was not actionable"
expect_status 64 /usr/bin/env TOKENBOARD_CLAUDE_PROBE_ROOT=relative/root "$probe"

print "Tooling contracts verified"
