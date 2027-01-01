#!/bin/bash
# Rebuild and restart the bench with the current code.
cd "$(dirname "$0")"; ID=$(sed -n "s/^PROBE_BUNDLE_ID = //p" ../Engine/Config/Local.xcconfig); export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
bash build.sh sim | grep -E 'error|BUILD'; tail -3 .build-sim.log | grep -q SUCCEEDED || exit 1
D=$(xcrun simctl list devices booted | grep -oE '[0-9A-F-]{36}' | head -1); xcrun simctl install "$D" .build/Build/Products/Debug-iphonesimulator/Hover.app
C="$(xcrun simctl get_app_container "$D" $ID data)/Library/Caches"; rm -f "$C/ask.txt"
for _ in 1 2 3; do
  xcrun simctl launch --terminate-running-process "$D" $ID -bench YES ${LANGS:+-AppleLanguages "($LANGS)"} > /dev/null
  for _ in $(seq 16); do sleep .5; tail -1 "$C/journal.txt" | grep "bench ready" && exit; done
done; echo "the bench did not start"; exit 1
