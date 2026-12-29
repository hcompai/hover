#!/bin/sh
# Runs every test program; the X ones on Xvfb :62, started here when it is not already there.
set -eu
cd "$(dirname "$0")"
export LSAN_OPTIONS="suppressions=$PWD/lsan.supp:print_suppressions=0"
export DISPLAY="${DISPLAY_TEST:-:62}"
started=""
if ! xdpyinfo -display "$DISPLAY" >/dev/null 2>&1; then
  Xvfb "$DISPLAY" -screen 0 1280x800x24 -nolisten tcp >/dev/null 2>&1 &
  started=$!
  sleep 1
fi
trap '[ -n "$started" ] && kill "$started"' EXIT
failed=0
for t in build/test_*; do
  if "$t"; then echo "PASS $t"; else echo "FAIL $t"; failed=1; fi
done
exit $failed
