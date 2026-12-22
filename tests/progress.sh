#!/bin/bash
# Progress and remaining time: runs the app's own calculation second by second against a known course, without encoding (~1 min).
set -euo pipefail
H="$(cd "$(dirname "$0")/.." && pwd)"; d=$(mktemp -d); trap 'rm -rf "$d" ~/Library/Caches/p ~/Library/HTTPStorages/p' EXIT
mkdir -p "$d/Sources" "$d/daten"; cp -R "$H/Sources/VTCore" "$H/Sources/VTOberflaeche" "$d/Sources/"; cp "$H/tests/progress.swift" "$d/main.swift"; cd "$d"
find Sources -name "*.swift" -exec sed -i "" "/^import VTCore$/d" {} +
nice -n 15 swiftc -swift-version 5 -j 4 -Onone -o p $(find Sources -name "*.swift") main.swift 2>&1 | grep "error:" | head -20 || true
printf '{"%s|%s":{"durchsatz":{"4k|filter":300},"einlesen":{"?":234000000},"nacharbeit":8.2,"schreiben":{"?":1050000000}}}' "$(sysctl -n machdep.cpu.brand_string)" "$(sw_vers -productVersion | cut -d. -f1)" > daten/erfahrung.json
VT_TEST_DATEN="$d/daten" ./p
