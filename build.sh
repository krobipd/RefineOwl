#!/bin/bash
# Builds dist/RefineOwl.app on an Apple silicon Mac (macOS 26 or later, Xcode with the macOS 26 SDK or later).
# Usage: ./build.sh [--install] [--zip]     --install: copy to /Applications     --zip: dist/RefineOwl.zip + checksum
set -euo pipefail
cd "$(dirname "$0")"
VERSION=1.8.3; BUILD=23
APP=dist/RefineOwl.app; INSTALL=0; ZIP=0
for a in "$@"; do case "$a" in --install) INSTALL=1;; --zip) ZIP=1;; *) echo "unknown option $a"; exit 2;; esac; done

swift build -c release -j "${JOBS:-$(sysctl -n hw.ncpu)}"
B=.build/release
rm -rf dist && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" dist/AppIcon.iconset
cp $B/RefineOwl $B/vtenc "$APP/Contents/MacOS/"
# Sparkle (updates): framework from the Swift package
mkdir -p "$APP/Contents/Frameworks"
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$APP/Contents/Frameworks/Sparkle.framework"
# strip debug information: it contains the paths of the build machine. Then make sure none is left.
strip -S "$APP/Contents/MacOS/RefineOwl" "$APP/Contents/MacOS/vtenc"
if strings -a - "$APP"/Contents/MacOS/* | grep -F "$HOME/"; then echo "error: path of the build machine in the binary"; exit 1; fi

# icon
$B/vtvorschau --icon Symbol/RefineOwl.svg dist/icon.png >/dev/null
for s in 16 32 128 256 512; do
  sips -z $s $s dist/icon.png --out dist/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) dist/icon.png --out dist/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns dist/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"; rm -rf dist/AppIcon.iconset dist/icon.png

# languages (string catalog, source language German). xcstringstool creates no folder for "no"; macOS uses it -> copy of nb
xcrun xcstringstool compile Lokalisierung/Localizable.xcstrings --output-directory "$APP/Contents/Resources" >/dev/null
[ -d "$APP/Contents/Resources/no.lproj" ] || cp -R "$APP/Contents/Resources/nb.lproj" "$APP/Contents/Resources/no.lproj"
LANGS=""
for s in $(cat Lokalisierung/sprachen.txt); do
  [ -d "$APP/Contents/Resources/$s.lproj" ] || { echo "error: $s.lproj is missing"; exit 1; }
  LANGS="$LANGS<string>$s</string>"
done
cp LICENSE THIRD_PARTY.md "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>RefineOwl</string>
<key>CFBundleDisplayName</key><string>RefineOwl</string>
<key>CFBundleIdentifier</key><string>app.refineowl.RefineOwl</string>
<key>CFBundleExecutable</key><string>RefineOwl</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleDevelopmentRegion</key><string>de</string>
<key>CFBundleLocalizations</key><array>$LANGS</array>
<key>CFBundleAllowMixedLocalizations</key><true/>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.video</string>
<key>NSHighResolutionCapable</key><true/>
<key>SUFeedURL</key><string>https://github.com/krobipd/RefineOwl/releases/latest/download/appcast.xml</string>
<key>SUPublicEDKey</key><string>$(cat release/public-key.txt)</string>
<key>SUEnableAutomaticChecks</key><true/>
<key>SUAutomaticallyUpdate</key><true/>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
<key>NSHumanReadableCopyright</key><string>© 2026 krobi – MIT License</string>
</dict></plist>
PL
# ad hoc (no Apple developer account), from the inside out: Apple no longer recommends --deep for signing
SP="$APP/Contents/Frameworks/Sparkle.framework"
for x in "$SP"/Versions/B/XPCServices/*.xpc "$SP/Versions/B/Autoupdate" "$SP/Versions/B/Updater.app" "$SP" "$APP/Contents/MacOS/vtenc" "$APP"; do
  codesign --force --preserve-metadata=entitlements -s - "$x"
done
codesign --verify --deep --strict "$APP"
echo "built: $APP $VERSION ($BUILD), $(ls -d "$APP"/Contents/Resources/*.lproj | wc -l | tr -d ' ') languages"

if [ $ZIP = 1 ]; then
  (cd dist && ditto -c -k --keepParent RefineOwl.app RefineOwl.zip && shasum -a 256 RefineOwl.zip | tee RefineOwl.zip.sha256)
fi
if [ $INSTALL = 1 ]; then
  if pgrep -f "/Applications/RefineOwl.app/Contents/MacOS/" >/dev/null; then echo "error: RefineOwl is running"; exit 1; fi
  rm -rf /Applications/RefineOwl.app && cp -R "$APP" /Applications/
  codesign --verify --deep --strict /Applications/RefineOwl.app
  echo "installed: /Applications/RefineOwl.app $VERSION"
fi
