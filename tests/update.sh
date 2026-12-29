#!/bin/bash
# Real update: an older copy of the app finds dist/appcast.xml on a local server, loads the zip, quits and must then be the new version.
# Also checks that a wrong signature is refused. Run "./build.sh --zip" first; needs SPARKLE_KEY. Starts the app for a few seconds,
# so do not run it on a Mac where RefineOwl is in use (~1 min).
# Usage: tests/update.sh [RefineOwl.app of an earlier release, default: the new app with version 0.0.1]
set -euo pipefail
ALT=${1:+$(cd "$1" && pwd)}
cd "$(dirname "$0")/.."; W=$PWD
if pgrep -x RefineOwl >/dev/null; then echo "error: RefineOwl is running"; exit 1; fi
D=$(mktemp -d); PORT=18766; mkdir "$D/srv" "$D/daten"; trap 'kill $SRV 2>/dev/null || true; rm -rf "$D"' EXIT
U=Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate
V=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" dist/RefineOwl.app/Contents/Info.plist)
ver() { /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$D/RefineOwl.app/Contents/Info.plist"; }
(cd "$D/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1) >"$D/http.log" 2>&1 & SRV=$!
old() {   # older copy; may load from the local server without https
  rm -rf "$D/RefineOwl.app"; ditto "${ALT:-dist/RefineOwl.app}" "$D/RefineOwl.app"; P="$D/RefineOwl.app/Contents/Info.plist"
  [ -n "$ALT" ] || /usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString 0.0.1" -c "Set CFBundleVersion 1" "$P"
  /usr/libexec/PlistBuddy -c "Add NSAppTransportSecurity dict" -c "Add NSAppTransportSecurity:NSAllowsArbitraryLoads bool true" "$P"
  # only the changed outer package: the updater inside must run exactly as build.sh signed it
  codesign --force --preserve-metadata=entitlements -s - "$D/RefineOwl.app" 2>/dev/null; codesign --verify --deep --strict "$D/RefineOwl.app"
  cmp "$D/RefineOwl.app/$U" "${ALT:-dist/RefineOwl.app}/$U"
}
start() {   # quits by itself once the update is loaded; otherwise stopped after $1 seconds
  defaults delete app.refineowl.RefineOwl SULastCheckTime 2>/dev/null || true; rm -f "$D/zustand.txt"
  open -n --env VT_TEST_DATEN="$D/daten" --env VT_TEST_ZUSTAND="$D/zustand.txt" --env VT_TEST_BEENDEN=update --env VT_TEST_FEED=http://127.0.0.1:$PORT/appcast.xml "$D/RefineOwl.app"
  sleep 3; for _ in $(seq "$1"); do pgrep -x RefineOwl >/dev/null || return 0; sleep 1; done; grep -E 'zustand|updates' "$D/zustand.txt" || true; pkill -x RefineOwl || true; sleep 1
}
release/appcast.sh http://127.0.0.1:$PORT; cp "dist/RefineOwl.zip" "$D/srv/"
sed -E 's/edSignature="..../edSignature="AAAA/' dist/appcast.xml > "$D/srv/appcast.xml"
old; A=$(ver); [ "$A" != "$V" ]; start 20; echo "wrong signature: $(ver)"; [ "$(ver)" = "$A" ]; grep -q "GET /RefineOwl.zip" "$D/http.log"
cp dist/appcast.xml "$D/srv/"
old; start 40; for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(ver)" = "$V" ] && break; sleep 1; done
echo "right signature: $(ver)"; [ "$(ver)" = "$V" ]; codesign --verify --deep --strict "$D/RefineOwl.app"; cmp "$D/RefineOwl.app/Contents/MacOS/RefineOwl" dist/RefineOwl.app/Contents/MacOS/RefineOwl
echo "update ok: $A -> $V"
