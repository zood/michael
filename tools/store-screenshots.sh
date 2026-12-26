#!/bin/sh
#
# store-screenshots.sh takes the App Store screenshots on a simulator. It
# sets up screenshotcharacter01's friends (StoreSceneTests), then walks
# through the app as screenshotcharacter01 (StoreScreenshotTests).
#
# Usage:
#
#     tools/store-screenshots.sh <output directory> iphone
#     tools/store-screenshots.sh <output directory> duo <simulator ID>
#
# iphone uses the iPhone 17 simulator, whose screenshots are 1206 x 2622.
#
# duo uses an iPhone Duo simulator, which must first be unfolded, in
# portrait, in Device Hub. Its screenshots are the inner display, 2007 x
# 2853. XCTest can't capture that display, so this script does whenever
# the test asks. Find the simulator's ID with:
# xcrun simctl list devices available

set -eu
cd "$(dirname "$0")/.."
. ./test-accounts.env

if [ $# -lt 2 ]; then
    echo "usage: tools/store-screenshots.sh <output directory> iphone|duo [simulator ID]" >&2
    exit 1
fi
OUT="$1"
KIND="$2"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
rm -f "$OUT"/*.png "$OUT"/*.request

# The camera is latitude,longitude,zoom, framing the six friends in
# Thousand Oaks.
case "$KIND" in
iphone)
    DEVICE="iPhone 17"
    DESTINATION="platform=iOS Simulator,name=$DEVICE"
    CAMERA="34.1745,-118.8480,12.1"
    CAPTURE="app"
    ;;
duo)
    if [ $# -lt 3 ]; then
        echo "duo needs the simulator's ID" >&2
        exit 1
    fi
    DEVICE="$3"
    DESTINATION="platform=iOS Simulator,id=$DEVICE"
    CAMERA="34.1745,-118.8480,12.8"
    CAPTURE="host"
    # The inner display is the one 2007 pixels wide.
    DISPLAY_ID="$(xcrun simctl io "$DEVICE" enumerate | awk '/UUID:/ { uuid = $2 } /Default width: 2007$/ { print uuid }')"
    if [ -z "$DISPLAY_ID" ]; then
        echo "no inner display found on $DEVICE" >&2
        exit 1
    fi
    ;;
*)
    echo "unknown kind: $KIND (iphone or duo)" >&2
    exit 1
    ;;
esac

# Friends' avatars reach screenshotcharacter01 as messages that the first
# sign-in consumes, so the scene is set up again for each run.
if ! tools/integration-test.sh --store-scene > build/store-scene.log 2>&1; then
    echo "setting up the friends failed; see build/store-scene.log" >&2
    exit 1
fi

xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl ui "$DEVICE" appearance light
xcrun simctl location "$DEVICE" set 34.1706,-118.8376
xcrun simctl status_bar "$DEVICE" override --time 9:41 --dataNetwork wifi --wifiMode active \
    --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100

xcodebuild build-for-testing -project Michael.xcodeproj -scheme MichaelUITests \
    -destination "$DESTINATION" -derivedDataPath build -quiet
# The location permission can be granted only to an installed app.
xcrun simctl install "$DEVICE" build/Build/Products/Debug-iphonesimulator/Michael.app
xcrun simctl privacy "$DEVICE" grant location-always xyz.zood.michael

WATCHER=""
cleanup() {
    if [ -n "$WATCHER" ]; then
        kill "$WATCHER" 2>/dev/null || true
    fi
    xcrun simctl status_bar "$DEVICE" clear
    rm -f "$OUT"/*.request
}
trap cleanup EXIT

if [ "$CAPTURE" = host ]; then
    # Capture the inner display whenever the test leaves a request.
    (
        while true; do
            for request in "$OUT"/*.request; do
                if [ ! -e "$request" ]; then
                    continue
                fi
                name="$(basename "$request" .request)"
                xcrun simctl io "$DEVICE" screenshot --display="$DISPLAY_ID" "$OUT/$name.partial" >/dev/null 2>&1
                mv "$OUT/$name.partial" "$OUT/$name.png"
                rm -f "$request"
            done
            sleep 0.5
        done
    ) &
    WATCHER=$!
fi

TEST_RUNNER_ZOOD_TEST_USERNAME_1="$ZOOD_TEST_USERNAME_1" \
TEST_RUNNER_ZOOD_TEST_PASSWORD="$ZOOD_TEST_PASSWORD" \
TEST_RUNNER_STORE_SCREENSHOT_DIR="$OUT" \
TEST_RUNNER_STORE_CAMERA="$CAMERA" \
TEST_RUNNER_STORE_CAPTURE="$CAPTURE" \
xcodebuild test-without-building -project Michael.xcodeproj -scheme MichaelUITests \
    -destination "$DESTINATION" -derivedDataPath build -quiet \
    -only-testing:MichaelUITests/StoreScreenshotTests

# The unit tests, which set up the scene, run inside the app on the iPhone
# 17. Left signed in as screenshotcharacter01, it would take the avatar
# messages meant for the next run.
if [ "$KIND" = iphone ]; then
    xcrun simctl uninstall "$DEVICE" xyz.zood.michael
fi

echo "Screenshots in $OUT"
