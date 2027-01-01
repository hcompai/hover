#!/bin/bash
# After a change in Bench/: rebuild the hands and restart everything.
cd "$(dirname "$0")"; export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; D=$(xcrun simctl list devices booted | grep -oE '[0-9A-F-]{36}' | head -1)
[ -f .build-run.pid ] && kill "$(cat .build-run.pid)" && rm .build-run.pid
bash rebench.sh | head -1
xcodebuild build-for-testing -project Hover.xcodeproj -scheme Bench -skipMacroValidation -clonedSourcePackagesDirPath ../Engine/.build/DerivedData/SourcePackages -destination "id=$D" -derivedDataPath .build CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E 'error:|TEST BUILD'
bash bench.sh start 2>&1 | tail -1
