#!/bin/sh
#
# refresh-store-scene.sh prepares the friends shown in the App Store
# screenshots, screenshotcharacter02 to 07, for signing in to
# screenshotcharacter01 on a new device. It moves them to their places and
# sends their avatars to screenshotcharacter01. Run it just before that
# sign-in, while no other device is signed in to screenshotcharacter01,
# since the first device to sign in retrieves the avatars.
#
# It uses the password in test-accounts.env, needs Go, and runs on Linux and
# macOS.
#
# Usage:
#
#     tools/refresh-store-scene.sh

set -eu
cd "$(dirname "$0")/.."
. ./test-accounts.env
cd tools/refresh-store-scene
ZOOD_TEST_PASSWORD="$ZOOD_TEST_PASSWORD" exec go run .
