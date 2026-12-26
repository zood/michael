#!/bin/sh
#
# testflight-upload.sh archives a Release build and uploads it to App Store
# Connect. It appears in TestFlight once Apple has processed it, which
# usually takes a few minutes to half an hour.
#
# The build number is the number of commits in the current branch, so each
# upload has to come from a newer commit than the last one. App Store
# Connect rejects a build number it has already received. The version
# (MARKETING_VERSION) is set in the project.
#
# The upload uses the Apple account signed in to Xcode.
#
# Usage:
#
#     tools/testflight-upload.sh

set -eu
cd "$(dirname "$0")/.."

BUILD_NUMBER="$(git rev-list --count HEAD)"
if [ -n "$(git status --porcelain)" ]; then
    echo "warning: uncommitted changes go into build $BUILD_NUMBER" >&2
fi

xcodebuild archive -project Michael.xcodeproj -scheme Michael -configuration Release \
    -destination 'generic/platform=iOS' -archivePath build/TestFlight/Michael.xcarchive \
    -derivedDataPath build -allowProvisioningUpdates -quiet \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
xcodebuild -exportArchive -archivePath build/TestFlight/Michael.xcarchive \
    -exportOptionsPlist Config/ExportOptions-TestFlight.plist -exportPath build/TestFlight/export \
    -allowProvisioningUpdates -quiet
echo "Uploaded build $BUILD_NUMBER"
