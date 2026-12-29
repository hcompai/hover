#!/usr/bin/env bash
# Starts, once per X display, a D-Bus session bus and the AT-SPI accessibility bus, with accessibility switched on, then
# prints the environment that every process of that screen (Chromium, Hover, Freefall) needs to share them:
#   eval "$(a11y-session.sh 61)"
# Idempotent: a second call reuses the running buses. Headless: needs no desktop session.
set -euo pipefail

display="${1:?usage: a11y-session.sh <display number>}"
display="${display#:}"
state="${XDG_RUNTIME_DIR:-/tmp}/hover-a11y-${display}"
mkdir -p "$state"
chmod 700 "$state"

alive() { [[ -s "$state/$1.pid" ]] && kill -0 "$(cat "$state/$1.pid")" 2>/dev/null; }

if ! alive dbus; then
  dbus-daemon --session --fork --print-address=3 --print-pid=4 3>"$state/address" 4>"$state/dbus.pid"
fi
export DBUS_SESSION_BUS_ADDRESS="$(cat "$state/address")"
export DISPLAY=":$display"

a11y_address() {
  dbus-send --session --print-reply=literal --reply-timeout=1000 --dest=org.a11y.Bus /org/a11y/bus org.a11y.Bus.GetAddress \
    2>/dev/null | tr -d ' '
}

if ! alive launcher; then
  # The launcher also writes the bus address on the X root window (AT_SPI_BUS) when the display is up.
  setsid /usr/libexec/at-spi-bus-launcher --launch-immediately </dev/null >"$state/launcher.log" 2>&1 &
  echo $! >"$state/launcher.pid"
fi
for _ in $(seq 50); do
  address="$(a11y_address)" && [[ -n "$address" ]] && break
  sleep 0.1
done
[[ -n "${address:-}" ]] || { echo "a11y-session: the AT-SPI bus did not start, see $state/launcher.log" >&2; exit 1; }

# Toolkits (Chromium's included) read this before they load their bridge.
dbus-send --session --type=method_call --dest=org.a11y.Bus /org/a11y/bus org.freedesktop.DBus.Properties.Set \
  string:org.a11y.Status string:IsEnabled variant:boolean:true

registry_up() {
  dbus-send --bus="$address" --print-reply --reply-timeout=1000 --dest=org.a11y.atspi.Registry \
    /org/a11y/atspi/accessible/root org.a11y.atspi.Accessible.GetRole >/dev/null 2>&1
}
# The bus would activate the registry with --use-gnome-session, which exits at once without GNOME: start it ourselves.
if ! alive registry || ! registry_up; then
  AT_SPI_BUS_ADDRESS="$address" setsid /usr/libexec/at-spi2-registryd </dev/null >"$state/registry.log" 2>&1 &
  echo $! >"$state/registry.pid"
  for _ in $(seq 50); do registry_up && break; sleep 0.1; done
fi
registry_up || { echo "a11y-session: the AT-SPI registry did not start, see $state/registry.log" >&2; exit 1; }

printf "export DISPLAY='%s'\n" "$DISPLAY"
printf "export DBUS_SESSION_BUS_ADDRESS='%s'\n" "$DBUS_SESSION_BUS_ADDRESS"
printf "export AT_SPI_BUS_ADDRESS='%s'\n" "$address"
printf 'export ACCESSIBILITY_ENABLED=1\n'
