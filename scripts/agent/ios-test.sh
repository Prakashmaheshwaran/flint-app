#!/usr/bin/env bash
# Run iOS unit tests on an explicitly targeted simulator UDID (never auto-pick).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/agent/common.sh
source "$here/common.sh"

ios_dir=${IOS_DIR:-ios-app}
derived_data=${IOS_DERIVED_DATA:-$ios_dir/DerivedData}
# Keep the authorized device identifier in the local checkout, never in source.
if ! simulator=$(git config --local --get flint.iosSimulatorUDID) || [[ -z "$simulator" ]]; then
    echo 'Select your approved iPhone 17 with git config --local flint.iosSimulatorUDID <UDID> before testing.' >&2
    exit 2
fi
case "${IOS_SIM:-iPhone 17}" in
  "iPhone 17"|"$simulator") ;;
  *) echo "Expected the approved iPhone 17 UDID: $simulator" >&2; exit 2 ;;
esac
resolver_args=("$simulator" --require-udid --require-idle --runtime "iOS 27.2")

(cd "$ios_dir" && xcodegen generate)
resolved=$(xcrun simctl list devices available --json | python3 "$here/ios-device.py" "${resolver_args[@]}" --details)
IFS=$'\t' read -r device state sim_name sim_runtime <<< "$resolved"
[[ "$sim_name" == "iPhone 17" ]] || exit 2
case "$state" in
  Shutdown) ;;
  *) echo "Simulator $device ($sim_name, $sim_runtime) is in state $state; wait for it to settle and retry." >&2; exit 2 ;;
esac

echo "Using simulator: $sim_name ($sim_runtime, state=$state)"
xcodebuild test -project "$ios_dir/Flint.xcodeproj" -scheme Flint \
  -derivedDataPath "$derived_data" \
  -destination "platform=iOS Simulator,id=$device" \
  -parallel-testing-enabled NO \
  -maximum-concurrent-test-simulator-destinations 1 \
  CODE_SIGNING_ALLOWED=NO
