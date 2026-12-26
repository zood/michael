#!/bin/sh
#
# integration-test.sh runs the tests that talk to the production API server,
# using the accounts in test-accounts.env.
#
# Usage:
#
#     tools/integration-test.sh                  read-only tests
#     tools/integration-test.sh --writes         also the tests that change accounts
#     tools/integration-test.sh --register NAME  also register account NAME
#                                                (screenshotcharacter08 or later)
#     tools/integration-test.sh --device NAME    ask the account NAME, signed in on a
#                                                real device, for a fresh location
#     tools/integration-test.sh --store-scene    set up the friends shown in the App Store
#                                                screenshots (avatars and locations)

set -eu
cd "$(dirname "$0")/.."
. ./test-accounts.env

ALLOW_WRITES=0
REGISTER_USERNAME=""
DEVICE_USERNAME=""
STORE_AVATARS=""
ONLY="-only-testing:MichaelTests/IntegrationTests"
while [ $# -gt 0 ]; do
    case "$1" in
    --writes)
        ALLOW_WRITES=1
        ONLY="$ONLY -only-testing:MichaelTests/WriteIntegrationTests"
        ;;
    --device)
        ALLOW_WRITES=1
        DEVICE_USERNAME="$2"
        ONLY="-only-testing:MichaelTests/WriteIntegrationTests/testRequestLocationFromDevice"
        shift
        ;;
    --store-scene)
        ALLOW_WRITES=1
        STORE_AVATARS="$(pwd)/build/store-avatars"
        ONLY="-only-testing:MichaelTests/StoreSceneTests"
        ;;
    --register)
        ALLOW_WRITES=1
        REGISTER_USERNAME="$2"
        ONLY="-only-testing:MichaelTests/WriteIntegrationTests/testRegistration"
        shift
        ;;
    *)
        echo "unknown argument: $1" >&2
        exit 1
        ;;
    esac
    shift
done

# The App Store scene's avatars are cropped out of the sheet of avatars,
# 512 points square like the app's own (sips comes with macOS). Each
# argument is the file name, then the left and top of the square in the
# 4000 x 4407 sheet.
if [ -n "$STORE_AVATARS" ]; then
    mkdir -p "$STORE_AVATARS"
    crop_avatar() {
        sips -s format jpeg -s formatOptions 80 -c 841 841 --cropOffset "$3" "$2" \
            ../art/avatars.jpg --out "$STORE_AVATARS/crop.jpg" >/dev/null
        sips -z 512 512 "$STORE_AVATARS/crop.jpg" --out "$STORE_AVATARS/$1" >/dev/null
    }
    crop_avatar 02.jpg 108 130
    crop_avatar 03.jpg 1095 130
    crop_avatar 04.jpg 108 1203
    crop_avatar 05.jpg 3061 130
    crop_avatar 06.jpg 108 2273
    crop_avatar 07.jpg 2078 1203
    rm "$STORE_AVATARS/crop.jpg"
fi

# xcodebuild passes TEST_RUNNER_-prefixed variables to the test process
# without the prefix.
TEST_RUNNER_ZOOD_TEST_USERNAME_1="$ZOOD_TEST_USERNAME_1" \
TEST_RUNNER_ZOOD_TEST_USERNAME_2="$ZOOD_TEST_USERNAME_2" \
TEST_RUNNER_ZOOD_TEST_PASSWORD="$ZOOD_TEST_PASSWORD" \
TEST_RUNNER_ZOOD_TEST_ALLOW_WRITES="$ALLOW_WRITES" \
TEST_RUNNER_ZOOD_TEST_REGISTER_USERNAME="$REGISTER_USERNAME" \
TEST_RUNNER_ZOOD_TEST_DEVICE_USERNAME="$DEVICE_USERNAME" \
TEST_RUNNER_ZOOD_TEST_STORE_AVATARS="$STORE_AVATARS" \
xcodebuild test -project Michael.xcodeproj -scheme Michael \
    -destination 'platform=iOS Simulator,name=iPhone 17' \
    -derivedDataPath build \
    $ONLY
