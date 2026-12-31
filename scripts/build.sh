#!/bin/bash
# Build build/Hover.app.
#   scripts/build.sh          build + sign
#   scripts/build.sh --run    also (re)launch; --take quits the Hover of another worktree first
#
# Signs with a stable Apple Development identity: macOS ties the Accessibility and
# Screen Recording grants to the signature, and ad-hoc signatures change on every build.
set -euo pipefail
cd "$(dirname "$0")/.."
# HOVER_PREVIEW=1: a build that stays out of the way of the installed app (own bundle id, no
# hover:// scheme, not registered with Launch Services), to try the setup window or take snapshots.
PREVIEW="${HOVER_PREVIEW:-}"
BUNDLE_ID="${HOVER_BUNDLE_ID:-$([ -n "$PREVIEW" ] && echo io.holodive.agent.preview || echo io.holodive.agent)}"
# HOVER_DEBUG=1: a debug build, slower to run but ready in seconds (scripts/dev.sh).
CONFIG=$([ -n "${HOVER_DEBUG:-}" ] && echo debug || echo release)
RUN= TAKE=
for arg in "$@"; do case "$arg" in --run) RUN=1 ;; --take) TAKE=--take ;; esac; done
[ -z "$RUN" ] || scripts/quit.sh --check $TAKE
# Shown in the menu bar, to know which branch is open. Not in a package.
BRANCH=
if [ -z "${HOVER_NO_REGISTER:-}" ]; then
  BRANCH=$(git branch --show-current 2>/dev/null | sed 's/&/\&amp;/g; s/</\&lt;/g' || true)
  BRANCH=${BRANCH:-$(git rev-parse --short HEAD 2>/dev/null || true)}
fi
IDENTITY="${HOVER_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
# Else the local identity from scripts/signing.sh (stable, so grants survive rebuilds).
LOCAL_KC="$HOME/Library/Keychains/holodive-signing.keychain-db"
KC_ARGS=()
# A worktree without .signing uses the one of the main checkout.
SIGNING=.signing
[ -f "$SIGNING/keychain.pass" ] || SIGNING="$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')/.signing"
if [ -z "$IDENTITY" ] && [ -f "$LOCAL_KC" ] && [ -f "$SIGNING/keychain.pass" ]; then
  security unlock-keychain -p "$(cat "$SIGNING/keychain.pass")" "$LOCAL_KC"
  IDENTITY=$(security find-identity -p codesigning "$LOCAL_KC" | awk '/HoloDive Local Signing/ {print $2; exit}')
  [ -n "$IDENTITY" ] && KC_ARGS=(--keychain "$LOCAL_KC")
fi
IDENTITY="${IDENTITY:--}"   # fall back to ad-hoc (grants will not survive rebuilds)
# Notarization needs the hardened runtime and Apple's timestamp. Every build gets the runtime, so a missing
# entitlement shows before a release; only Developer ID builds call the timestamp server.
SIGN=(--force --options runtime ${KC_ARGS[@]+"${KC_ARGS[@]}"} --sign "$IDENTITY")
case "$IDENTITY" in "Developer ID Application"*) SIGN+=(--timestamp) ;; *) SIGN+=(--timestamp=none) ;; esac

# Fail loudly: never package a stale binary left over from an earlier successful build.
BIN=.build/swiftc/$CONFIG/Hover
[ "$CONFIG" = release ] && rm -f "$BIN"
if ! LOG=$(scripts/compile.sh "$CONFIG" 2>&1); then
  echo "$LOG" | grep -E 'error' >&2 || echo "$LOG" >&2
  echo "build failed" >&2; exit 1
fi
[ -x "$BIN" ] || { echo "build failed: no binary" >&2; exit 1; }
# Where Hover looks for a newer version: only in a build H signs, so a build from the source never replaces itself.
case "$IDENTITY" in "Developer ID Application"*) FEED=https://github.com/hcompai/hover/releases/latest/download/appcast.xml ;; *) FEED= ;; esac
FEED=${HOVER_FEED_URL-$FEED}
GIT_REV=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
git diff --quiet HEAD 2>/dev/null || GIT_REV="$GIT_REV-dirty"

APP=build/Hover.app; C=$APP/Contents
[ -z "$RUN" ] || scripts/quit.sh $TAKE
rm -rf "$APP"; mkdir -p "$C/MacOS" "$C/Resources"
cp "$BIN" "$C/MacOS/Hover"
cp Resources/HoverIcon.png "$C/Resources/"
cp LICENSE THIRD_PARTY_NOTICES.md "$C/Resources/"
if [ "${HOVER_NO_ELEVENLABS_CLI:-}" != 1 ]; then
  bash scripts/elevenlabs.sh "$C"
  codesign "${SIGN[@]}" --identifier "$BUNDLE_ID.elevenlabs" "$C/Helpers/elevenlabs"
fi
scripts/sparkle.sh "$C" >/dev/null
SPARKLE=$C/Frameworks/Sparkle.framework
for part in "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app" "$SPARKLE"; do codesign "${SIGN[@]}" "$part"; done
mkdir -p "$C/Resources/Fonts" && cp Resources/Fonts/* "$C/Resources/Fonts/"
cp -R Resources/SileroVAD.mlmodelc "$C/Resources/"
mkdir -p "$C/Resources/Logos" && cp Resources/Logos/*.svg "$C/Resources/Logos/"
mkdir -p "$C/Resources/Acts" && cp Resources/Acts/* "$C/Resources/Acts/"
mkdir -p "$C/Resources/Legal" && cp Resources/Legal/*.md "$C/Resources/Legal/"
if [ ! -f build/Hover.icns ] || [ Resources/HoverIcon.png -nt build/Hover.icns ]; then
  rm -rf build/icon.iconset; mkdir -p build/icon.iconset
  for s in 16 32 128 256 512; do
    sips -z $s $s Resources/HoverIcon.png --out build/icon.iconset/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) Resources/HoverIcon.png --out build/icon.iconset/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil --convert icns --output build/Hover.icns build/icon.iconset
fi
cp build/Hover.icns "$C/Resources/Hover.icns"
cat > "$C/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Hover</string>
  <key>CFBundleName</key><string>Hover</string>
  <key>CFBundleIconFile</key><string>Hover.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.12 ($GIT_REV)</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>${HOVER_MACOS:-14.0}</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Hover listens while you talk to it.</string>
  <key>NSCameraUsageDescription</key><string>Hover looks through the camera when you ask it to read a drawing you hold up.</string>
  <key>NSAppleEventsUsageDescription</key><string>Hover works in the apps you ask it to use.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Hover connects to your own model server if you run it on another machine of your network.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Hover looks at your screen to operate your Mac for you.</string>
$([ -n "$BRANCH" ] && echo "  <key>HoverBranch</key><string>$BRANCH</string>")
$([ -n "$FEED" ] && echo "  <key>SUFeedURL</key><string>$FEED</string>")
$([ -z "$PREVIEW" ] && cat <<URLS
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>$BUNDLE_ID</string>
    <key>CFBundleURLSchemes</key><array><string>hover</string><string>holoprime</string></array>
  </dict></array>
URLS
)
</dict></plist>
PLIST
# Readable and runnable by any user whatever the umask: owner-only files make another Mac call the app damaged.
chmod -R u+rwX,go+rX-w "$APP"
# The hardened runtime loads a framework of the same Apple team only. A local or ad hoc identity has no team.
ENTITLEMENTS=Resources/Hover.entitlements
if [ "$(codesign -dv "$SPARKLE" 2>&1 | sed -n 's/^TeamIdentifier=//p')" = "not set" ]; then
  ENTITLEMENTS=build/local.entitlements
  cp Resources/Hover.entitlements "$ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.disable-library-validation bool true' "$ENTITLEMENTS"
fi
codesign "${SIGN[@]}" --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict "$APP" 2>/dev/null || [ "$IDENTITY" != "-" ]   # a local identity is not trusted for --verify; TCC only needs it stable
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Registered with Launch Services (for hover:// links) unless it is a preview or a package build.
[ -z "$PREVIEW" ] && [ -z "${HOVER_NO_REGISTER:-}" ] && $LSREG -f "$APP"
echo "Built $APP (signed: ${IDENTITY%% (*})"
if [ "$IDENTITY" = "-" ]; then
  echo "warning: signed ad hoc, macOS may ask for permissions again after a rebuild. Run scripts/signing.sh once in your first checkout (docs/development.md)." >&2
fi
[ -z "$RUN" ] || open "$APP"
true
