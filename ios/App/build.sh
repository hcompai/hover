#!/bin/bash
# build.sh sim | phone. Prints the errors and the outcome; the whole log is in .build-<which>.log
cd "$(dirname "$0")"; export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
if [ "$1" = phone ]; then A=(-destination 'generic/platform=iOS' -derivedDataPath .build-phone -allowProvisioningUpdates)
else A=(-destination 'generic/platform=iOS Simulator' -derivedDataPath .build CODE_SIGNING_ALLOWED=NO); fi
xcodebuild -project Hover.xcodeproj -scheme Hover -skipMacroValidation -configuration Debug -clonedSourcePackagesDirPath ../Engine/.build/DerivedData/SourcePackages "${A[@]}" build > ".build-$1.log" 2>&1
grep -E '^/.*error:|(Sources|Common|Widget)/.*warning:|BUILD (SUCC|FAIL)' ".build-$1.log" | sort -u | cut -c1-260 | head -30
