#!/bin/bash
# fresh.sh: closes the simulator's apps, so that a test does not start on what the last one left.
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; D=$(xcrun simctl list devices booted | grep -oE '[0-9A-F-]{36}' | head -1)
for a in MobileAddressBook DocumentsApp Maps mobilesafari mobileslideshow reminders mobilecal Preferences; do xcrun simctl terminate "$D" com.apple.$a 2>/dev/null & done; wait
