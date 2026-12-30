#!/bin/zsh
set -euo pipefail

script_dir=${0:A:h}
repository_root=${script_dir:h}
cd "$repository_root"

# Processor time, not time on the clock: on a busy machine the clock also counts the time other programs run. Sharing
# caches and cores still makes processor time a little higher, never lower, so one run within the limit settles it.
maximum_cpu_seconds=${TOKENBOARD_BENCHMARK_MAX_CPU_SECONDS:-8}
maximum_runs=3
maximum_rss_bytes=${TOKENBOARD_BENCHMARK_MAX_RSS_BYTES:-536870912}
metrics_file=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/tokenboard-benchmark.XXXXXX")
output_file=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/tokenboard-benchmark.XXXXXX")
trap '/bin/rm -f -- "$metrics_file" "$output_file"' EXIT

# Build once outside the measurement so the gate measures import behavior,
# not an incidental compiler cache miss.
swift test --filter ImportBenchmarkTests >/dev/null
binary_directory=$(swift build --show-bin-path)
# Older SwiftPM builds one combined bundle; the Swift Build backend builds one per test target.
test_bundle=
for candidate in TokenboardPackageTests TokenboardCoreTests; do
  if [[ -d "$binary_directory/$candidate.xctest" ]]; then
    test_bundle="$binary_directory/$candidate.xctest"
    break
  fi
done
if [[ -z "$test_bundle" ]]; then
  print -u2 "unable to locate the built Tokenboard test bundle in $binary_directory"
  exit 65
fi

for (( run = 1; run <= maximum_runs; run++ )); do
  TOKENBOARD_RUN_BENCHMARK=1 /usr/bin/time -l -o "$metrics_file" \
    /usr/bin/xcrun xctest \
      -XCTest TokenboardCoreTests.ImportBenchmarkTests/testImportsFiveThousandOneHundredFilesIdempotently \
      "$test_bundle" 2>&1 | /usr/bin/tee "$output_file"
  # A filter that matches nothing, or a skipped test, succeeds in no time.
  if ! /usr/bin/grep -q 'Executed 1 test, with 0 failures' "$output_file"; then
    print -u2 "the import benchmark did not run"
    exit 65
  fi

  elapsed_seconds=$(/usr/bin/awk '$2 == "real" { print $1; exit }' "$metrics_file")
  cpu_seconds=$(/usr/bin/awk '
    $2 == "real" && $4 == "user" && $6 == "sys" { printf "%.2f\n", $3 + $5; exit }
  ' "$metrics_file")
  maximum_rss=$(/usr/bin/awk '
    $2 == "maximum" && $3 == "resident" && $4 == "set" { print $1; exit }
  ' "$metrics_file")
  if [[ ! "$elapsed_seconds" =~ '^[0-9]+([.][0-9]+)?$' \
      || ! "$cpu_seconds" =~ '^[0-9]+([.][0-9]+)?$' \
      || ! "$maximum_rss" =~ '^[0-9]+$' ]]; then
    print -u2 "unable to read import benchmark resource metrics"
    exit 65
  fi
  if (( maximum_rss > maximum_rss_bytes )); then
    print -u2 "import benchmark exceeded ${maximum_rss_bytes} bytes RSS: ${maximum_rss}"
    exit 1
  fi
  if (( cpu_seconds <= maximum_cpu_seconds )); then
    print "Import benchmark passed: ${cpu_seconds}s CPU, ${elapsed_seconds}s elapsed, ${maximum_rss} bytes maximum RSS"
    exit 0
  fi
  print -u2 "import benchmark run ${run} of ${maximum_runs} exceeded ${maximum_cpu_seconds}s CPU: ${cpu_seconds}s CPU, ${elapsed_seconds}s elapsed"
done

print -u2 "import benchmark exceeded ${maximum_cpu_seconds}s CPU in every run"
exit 1
