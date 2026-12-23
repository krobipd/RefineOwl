#!/bin/bash
# Writes dist/appcast.xml for dist/RefineOwl-<version>.zip: the file the app looks at for updates (attached to every release).
# Signs the zip with the EdDSA key from the environment variable SPARKLE_KEY. Run ./build.sh --zip first.
# Usage: SPARKLE_KEY=... release/appcast.sh [download folder, default: the release of this version on GitHub]
set -euo pipefail
cd "$(dirname "$0")/.."
P=dist/RefineOwl.app/Contents/Info.plist
V=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" $P); B=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" $P)
ZIP=dist/RefineOwl-$V.zip; URL=${1:-https://github.com/krobipd/RefineOwl/releases/download/v$V}
SIG=$(printf %s "$SPARKLE_KEY" | .build/artifacts/sparkle/Sparkle/bin/sign_update --ed-key-file - "$ZIP")   # edSignature="..." length="..."
NOTES=$(awk -v v="## $V" '$0==v{a=1;next} /^## /{a=0} a' CHANGELOG.md)
[ -n "$NOTES" ] || { echo "error: no section $V in CHANGELOG.md"; exit 1; }
cat > dist/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel>
<title>RefineOwl</title>
<item>
<title>$V</title>
<pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
<sparkle:version>$B</sparkle:version>
<sparkle:shortVersionString>$V</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
<sparkle:fullReleaseNotesLink>https://github.com/krobipd/RefineOwl/releases</sparkle:fullReleaseNotesLink>
<description sparkle:format="markdown"><![CDATA[$NOTES]]></description>
<enclosure url="$URL/RefineOwl-$V.zip" $SIG type="application/octet-stream"/>
</item>
</channel>
</rss>
XML
xmllint --noout dist/appcast.xml && echo "appcast: $V ($B)"
