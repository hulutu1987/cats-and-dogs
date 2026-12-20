#!/bin/bash
# Run the iOS test that receives a regular simulated APNs alert from SpringBoard.
set -euo pipefail
if [[ $# -ne 1 ]]; then echo 'Usage: verify-push.sh <booted-simulator-udid>' >&2; exit 2; fi
cd "$(dirname "$0")/.."
device="$1"
work="$(mktemp -d "${TMPDIR:-/tmp}/catsdogs-push.XXXXXX")"
export TEST_RUNNER_CATS_DOGS_TEST_SIM_PUSH=1
(
  for ((attempt=0; attempt<180; attempt++)); do
    container="$(xcrun simctl get_app_container "$device" com.example.catsdogs.dev.uitests.xctrunner data 2>/dev/null || true)"
    payload="$container/Documents/ios-notice-test.apns"
    if [[ -n "$container" && -f "$payload" && "$payload" -nt "$work/start" ]]; then
      xcrun simctl push "$device" com.example.catsdogs.dev "$payload"
      exit
    fi
    sleep 1
  done
  exit 1
) &
watcher=$!
trap 'kill "$watcher" 2>/dev/null || true' EXIT
touch "$work/start"
xcodebuild -project CatsAndDogs.xcodeproj -scheme CatsAndDogs -destination "id=$device" \
  -parallel-testing-enabled NO -only-testing:CatsAndDogsUITests/MobileFlowTests/testSimulatedSystemNotification \
  -derivedDataPath "$work/Build" -resultBundlePath "$work/Push.xcresult" test
