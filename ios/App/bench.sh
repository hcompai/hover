#!/bin/bash
# The simulated iPhone, driven by Hover with the real Holo.
#   bench.sh start | stop | ask "<request>" [seconds] | say yes|no|stop | log [lines] | shot <file>
cd "$(dirname "$0")"; export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; ID=$(sed -n "s/^PROBE_BUNDLE_ID = //p" ../Engine/Config/Local.xcconfig)
D=$(xcrun simctl list devices booted | grep -oE '[0-9A-F-]{36}' | head -1); [ -n "$D" ] || { echo "no simulator is running"; exit 1; }
C=$(xcrun simctl get_app_container "$D" $ID data 2>/dev/null)/Library/Caches
case "$1" in
start)
  xcodebuild test-without-building -project Hover.xcodeproj -scheme Bench -destination "id=$D" -derivedDataPath .build > .build-run.log 2>&1 & echo $! > .build-run.pid
  for _ in $(seq 60); do nc -z 127.0.0.1 8765 && break; sleep 1; done; nc -z 127.0.0.1 8765 || { echo "no hands"; tail -5 .build-run.log; exit 1; }
  nc -z 127.0.0.1 8766 2>/dev/null || { nohup python3 Bench/launcher.py "$D" > /dev/null 2>&1 & echo $! > .build-launcher.pid; }
  xcrun simctl launch --terminate-running-process "$D" $ID -bench YES ${LANGS:+-AppleLanguages "($LANGS)"} ;;
stop) xcrun simctl terminate "$D" $ID; kill "$(cat .build-run.pid)"; rm .build-run.pid; kill "$(cat .build-launcher.pid)"; rm .build-launcher.pid ;;
ask) N=$(wc -l < "$C/journal.txt"); printf '%s' "$2" > "$C/ask.tmp"; mv "$C/ask.tmp" "$C/ask.txt"
  for _ in $(seq $((${3:-90} * 2))); do sleep .5; tail -n +$((N + 2)) "$C/journal.txt" | grep -qE '\[(done|problem|asking)\]' && break; done; sleep .3; tail -n +$((N + 2)) "$C/journal.txt" | cut -c12- ;;
say) N=$(grep -c "" "$C/journal.txt"); printf "%s" "$2" > "$C/ask.txt"; for _ in $(seq $((${3:-60} * 2))); do sleep .5; tail -n +$((N + 2)) "$C/journal.txt" | grep -qE "\[(done|problem|asking)\]" && break; done; tail -n +$((N + 1)) "$C/journal.txt" | cut -c12- ;;
log) tail -"${2:-30}" "$C/journal.txt" ;;
shot) xcrun simctl io "$D" screenshot "$2" 2>/dev/null; sips -Z 1000 "$2" > /dev/null ;;
esac
