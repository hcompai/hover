#!/usr/bin/env bash
# Builds ax_test with ax_atspi.c, shows page.html in Chromium on display $1 (default 61), runs the tests.
set -euo pipefail
display="${1:-61}"
here="$(cd "$(dirname "$0")" && pwd)"
lib="$here/../.."
build="${TMPDIR:-/tmp}/ax-test-build"
mkdir -p "$build"
clang -std=c11 -Wall -Wextra -Werror -O2 -g -o "$build/ax_test" "$here/ax_test.c" "$lib/ax_atspi.c" \
  $(pkg-config --cflags --libs atspi-2 gobject-2.0 xcb) -lm
eval "$("$here/run-chromium.sh" "$display")"
"$build/ax_test" "/tmp/ax-centres-$display.txt"
env -u DISPLAY -u AT_SPI_BUS_ADDRESS DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent "$build/ax_test" --no-bus
