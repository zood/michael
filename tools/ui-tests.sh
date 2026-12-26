#!/bin/sh
#
# ui-tests.sh runs the UI tests in MichaelUITests on the simulator. They sign
# in to the production server with the account in test-accounts.env.
#
# Usage:
#
#     tools/ui-tests.sh [light|dark] [simulator name]
#
# The simulator's appearance is light unless dark is given. ThemeTests
# checks the system theme against whichever appearance the simulator has.
#
# The simulator is the iPhone 17 unless another is named, such as
# "iPhone Duo". When two simulators share a name, give the ID instead.
# List them with: xcrun simctl list devices available

set -eu
cd "$(dirname "$0")/.."
. ./test-accounts.env

APPEARANCE="${1:-light}"
DEVICE="${2:-iPhone 17}"
# A simulator ID has the form 8-4-4-4-12 hexadecimal digits.
case "$DEVICE" in
????????-????-????-????-????????????)
    DESTINATION="platform=iOS Simulator,id=$DEVICE"
    ;;
*)
    DESTINATION="platform=iOS Simulator,name=$DEVICE"
    ;;
esac
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl ui "$DEVICE" appearance "$APPEARANCE"
xcrun simctl location "$DEVICE" set 34.1706,-118.8376

xcodebuild build-for-testing -project Michael.xcodeproj -scheme MichaelUITests \
    -destination "$DESTINATION" -derivedDataPath build -quiet
# Skip the location permission prompt. The permission can be granted only
# to an installed app, so the app is installed first; on a new simulator it
# wouldn't be yet.
xcrun simctl install "$DEVICE" build/Build/Products/Debug-iphonesimulator/Michael.app
xcrun simctl privacy "$DEVICE" grant location-always xyz.zood.michael

TEST_RUNNER_ZOOD_TEST_USERNAME_1="$ZOOD_TEST_USERNAME_1" \
TEST_RUNNER_ZOOD_TEST_PASSWORD="$ZOOD_TEST_PASSWORD" \
xcodebuild test-without-building -project Michael.xcodeproj -scheme MichaelUITests \
    -destination "$DESTINATION" -derivedDataPath build -quiet
