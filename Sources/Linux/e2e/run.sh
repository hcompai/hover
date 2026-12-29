#!/bin/bash
# Usage: [HOVER_AX=on] run.sh PATH/TO/hover-run. Runs files in this folder; logs, profile and fake.log land here too.
# The end-to-end check on :63: openbox, Chromium on a page that is one big button, the fake model, hover-run.
set -u
export DISPLAY=:63
cd "$(dirname "$0")"; HERE=$PWD
pgrep -f "Xvfb :63" >/dev/null || { Xvfb :63 -screen 0 1280x800x24 >/dev/null 2>&1 & sleep 1; }
pgrep -f "openbox.*:63\|DISPLAY=:63 openbox" >/dev/null || { openbox >/dev/null 2>&1 & sleep 1; }
AXFLAG=""
if [ "${HOVER_AX:-off}" = on ]; then eval "$("$HERE/../scripts/a11y-session.sh" 63)"; AXFLAG=--force-renderer-accessibility; fi
CHROME=$(ls -d ~/.cache/ms-playwright/chromium-*/chrome-linux*/chrome | head -1)
rm -rf profile; $CHROME --user-data-dir=$PWD/profile --no-first-run --no-default-browser-check --disable-gpu --no-sandbox --start-maximized $AXFLAG \
  --app=file://$PWD/page.html >chrome.log 2>&1 &
CHROME_PID=$!
python3 fake_holo.py 18863 2>fake.log &
FAKE_PID=$!
sleep 4
HOLO_BASE_URL=http://127.0.0.1:18863/v1 HOVER_AX=${HOVER_AX:-off} timeout 120 "$1" --task "Click the big button" --seconds 60 --log-dir $PWD/logs
echo "exit $?"
echo "title: $(xdotool search --pid $CHROME_PID --name . getwindowname 2>/dev/null | sort -u | tr '\n' ' ')"
kill $CHROME_PID $FAKE_PID 2>/dev/null
cat fake.log
