#!/usr/bin/env bash
# Starts Xvfb, openbox and the accessibility session on display $1 (default 61), then Chromium on page.html. Prints the
# session environment. Chromium's centres go to /tmp/ax-centres-<display>.txt.
set -euo pipefail
display="${1:-61}"
here="$(cd "$(dirname "$0")" && pwd)"
if ! xdpyinfo -display ":$display" >/dev/null 2>&1; then
  setsid Xvfb ":$display" -screen 0 1920x1080x24 -nolisten tcp </dev/null >"/tmp/xvfb-$display.log" 2>&1 &
  for _ in $(seq 50); do xdpyinfo -display ":$display" >/dev/null 2>&1 && break; sleep 0.1; done
  DISPLAY=":$display" setsid openbox </dev/null >"/tmp/openbox-$display.log" 2>&1 &
fi
eval "$("$here/../../../scripts/a11y-session.sh" "$display")"
pkill -f "chromium.py /tmp/ax-centres-$display.txt" || true
rm -f "/tmp/ax-centres-$display.txt"
setsid "${PLAYWRIGHT_PYTHON:-$HOME/pw/bin/python}" "$here/chromium.py" "/tmp/ax-centres-$display.txt" </dev/null >"/tmp/chromium-$display.log" 2>&1 &
for _ in $(seq 300); do [[ -s "/tmp/ax-centres-$display.txt" ]] && break; sleep 0.1; done
[[ -s "/tmp/ax-centres-$display.txt" ]] || { echo "chromium did not start, see /tmp/chromium-$display.log" >&2; exit 1; }
"$here/../../../scripts/a11y-session.sh" "$display"
