#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    echo "Select full Xcode with the iOS platform installed in Xcode > Settings > Locations."
    exit 1
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/mizzle-iphone.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
plutil -lint App/Info.plist
bash check-listening.sh
plutil -lint MizzleAudio.xcodeproj/project.pbxproj
xcrun --sdk macosx swiftc -swift-version 5 App/Core.swift Checks/main.swift -o "$work/catalogue"
"$work/catalogue"
xcrun --sdk macosx swiftc -swift-version 5 App/RemoteCore.swift Checks/Remote/main.swift -o "$work/remote"
"$work/remote"
xcodebuild -project MizzleAudio.xcodeproj -scheme MizzleAudio -configuration Debug \
    -destination 'generic/platform=iOS' -derivedDataPath "$work/Build" \
    CODE_SIGNING_ALLOWED=NO build
echo "Unsigned iPhone build passed. Use Xcode with your own Team to install it on your phone."
