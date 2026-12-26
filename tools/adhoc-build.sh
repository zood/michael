#!/bin/sh
#
# adhoc-build.sh archives a Release build, exports it for ad hoc
# distribution, and installs it on a connected device.
#
# Ad hoc builds use the production push environment, like TestFlight and App
# Store builds, which is the environment the production oscar server sends
# to. (Builds run from Xcode use the sandbox, so oscar's pushes don't reach
# them.) The device must be registered in the developer account.
#
# Usage:
#
#     tools/adhoc-build.sh [device id]
#
# Without a device id, the build is exported but not installed. List devices
# with: xcrun devicectl list devices

set -eu
cd "$(dirname "$0")/.."

xcodebuild archive -project Michael.xcodeproj -scheme Michael -configuration Release \
    -destination 'generic/platform=iOS' -archivePath build/AdHoc/Michael.xcarchive \
    -derivedDataPath build -allowProvisioningUpdates -quiet
xcodebuild -exportArchive -archivePath build/AdHoc/Michael.xcarchive \
    -exportOptionsPlist Config/ExportOptions-AdHoc.plist -exportPath build/AdHoc/export \
    -allowProvisioningUpdates -quiet
echo "Exported build/AdHoc/export/Michael.ipa"

if [ $# -gt 0 ]; then
    xcrun devicectl device install app --device "$1" build/AdHoc/export/Michael.ipa
fi
