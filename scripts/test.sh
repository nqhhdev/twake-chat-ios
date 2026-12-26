#!/bin/bash
# Runs every unit test and stops with a non-zero exit code on the first failure.
#   1. scripts/check-architecture.sh on the repository, then its fixture tests (TWAK-36).
#   2. `swift test` in Packages/Domain and Packages/AppShared, on the macOS host (no simulator).
#   3. `xcodebuild test` with the TwakeChat test plan (TwakeChatTests, DesignSystemTests, MatrixDataTests)
#      on one iOS 26 simulator.
# Usage: scripts/test.sh
#        SIMULATOR_NAME='iPhone 17 Pro' scripts/test.sh    any installed iOS 26.x simulator; default iPhone 17
#        scripts/test.sh perf           the Performance test plan only, with the local e2e stack (needs Docker)
#                                       SIMULATOR_NAME may name a simulator on iOS 26 or newer for perf
#        scripts/test.sh perf unit      its unit measures only, without the stack
#        scripts/test.sh perf record    the whole plan, then writes docs/performance-baselines.md
set -euo pipefail

cd "$(dirname "$0")/.."

runtimes='^-- iOS 26[.]' wanted="iOS 26"
if [ "${1:-}" = perf ] && [ -n "${SIMULATOR_NAME:-}" ]; then
  runtimes='^-- iOS (2[6-9]|[3-9][0-9])[.]' wanted="iOS 26 or newer"
fi
SIMULATOR_NAME="${SIMULATOR_NAME:-iPhone 17}"

find_simulator() {
# The id of the first available simulator with that name under an accepted runtime.
simulator_id="$(xcrun simctl list devices available | awk -v name="$SIMULATOR_NAME" -v runtimes="$runtimes" '
  /^-- / { accepted = ($0 ~ runtimes); next }
  accepted && index($0, "    " name " (") == 1 {
    if (match($0, /\([0-9A-F-]{36}\)/)) { print substr($0, RSTART + 1, RLENGTH - 2); exit }
  }')"
if [ -z "$simulator_id" ]; then
  echo "error: no available $wanted simulator named '$SIMULATOR_NAME'." >&2
  echo "Set SIMULATOR_NAME to one listed under an $wanted runtime by: xcrun simctl list devices available" >&2
  exit 1
fi
}

run_performance() { # "" | unit | record
  local mode=$1 results=build/perf/Performance.xcresult
  local options=()
  case "$mode" in
    "" | record) ;;
    unit) options=(-skip-testing:TwakeChatUITests) ;;
    *) echo "usage: scripts/test.sh perf [unit|record]" >&2; exit 2 ;;
  esac
  if [ "$mode" = record ]; then python3 scripts/perf-baselines.py --check-tree; fi
  find_simulator
  rm -rf "$results"
  mkdir -p build/perf
  if [ "$mode" != unit ]; then
    unset E2E_HOMESERVER TEST_RUNNER_E2E_HOMESERVER
    export WEB_E2E="${WEB_E2E:-$PWD/e2e}"
    trap 'scripts/e2e.sh down' EXIT
    E2E_PERF_SEED=1 scripts/e2e.sh up
    export TEST_RUNNER_E2E_HISTORY_ROOM="E2E Large History" TEST_RUNNER_E2E_MEDIA_ROOM="E2E Media"
  fi
  echo "==> xcodebuild test, test plan Performance, $SIMULATOR_NAME ($wanted, $simulator_id)"
  xcodebuild test \
    -project TwakeChat.xcodeproj \
    -scheme TwakeChat \
    -testPlan Performance \
    -destination "platform=iOS Simulator,id=$simulator_id" \
    -resultBundlePath "$results" \
    ${options[@]+"${options[@]}"}
  xcrun xcresulttool get test-results summary --path "$results" > build/perf/summary.json
  xcrun xcresulttool get test-results metrics --path "$results" > build/perf/metrics.json
  local record=()
  if [ "$mode" = record ]; then record=(--record); fi
  python3 scripts/perf-baselines.py ${record[@]+"${record[@]}"} build/perf/summary.json build/perf/metrics.json \
    "$(git rev-parse --short HEAD 2>/dev/null || echo unknown)" > build/perf/report.md
  if [ "$mode" = record ]; then
    cp build/perf/report.md docs/performance-baselines.md
    echo "==> Wrote docs/performance-baselines.md"
  else
    cat build/perf/report.md
  fi
}

if [ "${1:-}" = perf ]; then
  run_performance "${2:-}"
  exit
fi

echo "==> scripts/check-architecture.sh"
scripts/check-architecture.sh
echo "==> scripts/tests/check_architecture_test.sh"
scripts/tests/check_architecture_test.sh

host_start=$SECONDS
for package in Packages/Domain Packages/AppShared; do
  echo "==> swift test --package-path $package"
  swift test --package-path "$package"
done
echo "==> Host tests passed in $((SECONDS - host_start)) s"

find_simulator

echo "==> xcodebuild test, test plan TwakeChat, $SIMULATOR_NAME (iOS 26, $simulator_id)"
TEST_RUNNER_TWAKE_SKIP_STAGING_INTEGRATION="${TEST_RUNNER_TWAKE_SKIP_STAGING_INTEGRATION:-${TWAKE_SKIP_STAGING_INTEGRATION:-}}" \
xcodebuild test \
  -project TwakeChat.xcodeproj \
  -scheme TwakeChat \
  -testPlan TwakeChat \
  -destination "platform=iOS Simulator,id=$simulator_id"
