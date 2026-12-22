#!/bin/bash
# Folder for temporary files on test disk images: normal, FAT32, read-only, removed before the start and while encoding (~4 min).
# Run "swift build -c release" first. Needs the tools from Homebrew. Works in a temporary folder and removes it.
R="$(cd "$(dirname "$0")/.." && pwd)/.build/release"
export PATH=/opt/homebrew/bin:$PATH; D=$(mktemp -d ~/refineowl-test.XXXX); cd "$D"; mkdir q z daten; export VT_TEST_DATEN=$D/daten; V="$R/vtvorschau"
printf '{}' > daten/x; cp ~/Library/Application\ Support/RefineOwl/abschnitte.json daten/ 2>/dev/null
hdiutil create -quiet -size 40g -type SPARSE -fs APFS -volname OWLTEST a; hdiutil create -quiet -size 1g -type SPARSE -fs MS-DOS -volname OWLFAT f; hdiutil create -quiet -size 100m -fs APFS -volname OWLRO -format UDRO -srcfolder q r
an(){ hdiutil attach -quiet -nobrowse "$@"; }; an a.sparseimage; an f.sparseimage; an r.dmg
for n in 1 2 3; do nice ffmpeg -v error -y -nostdin -f lavfi -i "testsrc2=s=1920x1080:r=24:d=60,noise=alls=20:allf=t" -f lavfi -i sine=440:d=60 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a ac3 -metadata:s:a language=ger -shortest q/film$n.mkv; done
f(){ grep -E 'Zwischenordner|gestartet|MELDUNG|angehalten|Fortsetzen ohne|Knoepfe|Ende:|titel|warum|film[0-9].*: (fertig|problem)' | cut -c1-330; }
echo "== FAT32"; $V --stapel $D/z $D/q/film1.mkv --zwischenordner /Volumes/OWLFAT </dev/null 2>&1 | f
echo "== schreibgeschuetzt"; $V --stapel $D/z $D/q/film1.mkv --zwischenordner /Volumes/OWLRO </dev/null 2>&1 | f
echo "== normal"; $V --stapel $D/z $D/q/film1.mkv --stufe aus --zwischenordner /Volumes/OWLTEST </dev/null 2>&1 | f; find /Volumes/OWLTEST -maxdepth 3 -not -path '*/.*'
echo "== vor dem Start abgezogen"; $V --stapel $D/z $D/q/film2.mkv --zwischenordner /Volumes/OWLTEST --vor-start "hdiutil detach -quiet -force /Volumes/OWLTEST" </dev/null 2>&1 | f; an a.sparseimage
echo "== beim Kodieren abgezogen"; $V --stapel $D/z $D/q/film2.mkv $D/q/film3.mkv --stufe stark --zwischenordner /Volumes/OWLTEST --bei-schritt-befehl kodieren "sleep 1; hdiutil detach -quiet -force /Volumes/OWLTEST" --angehalten-befehl "hdiutil attach -quiet -nobrowse $D/a.sparseimage" </dev/null 2>&1 | f
ls z; for v in OWLTEST OWLFAT OWLRO; do hdiutil detach -quiet -force /Volumes/$v; done; cd ~; rm -rf "$D"
