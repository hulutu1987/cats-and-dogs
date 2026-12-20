#!/usr/bin/env bash
# Local package and verification only. Pass --offline when dependencies are cached.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${JAVA_HOME:-}" && -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]]; then
    export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
sdk="$ANDROID_HOME/build-tools/36.0.0"
apk="app/build/outputs/apk/googleFull/app-googleFull.apk"

./gradlew :app:assembleGoogleFull :app:testGoogleFullUnitTest :app:testDebugUnitTest \
    :app:testReleaseUnitTest :app:lintGoogleFull --console=plain "$@"
"$sdk/apksigner" verify --verbose --print-certs "$apk"
"$sdk/aapt" dump badging "$apk" | grep '^package:'
unzip -p "$apk" assets/live.js | cmp - ../Service/deploy/full/live.js
shasum -a 256 "$apk" ../Service/deploy/full/live.js
tail -n 1 app/build/reports/lint-results-googleFull.txt
