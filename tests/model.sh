#!/bin/bash
# Presets, languages, file names, folders, Trash and keyboard control of the film list, without visible windows and without encoding (~10 s).
# Run "swift build -c release" first.
R="$(cd "$(dirname "$0")/.." && pwd)/.build/release"
D=$(mktemp -d); VT_TEST_DATEN=$D "$R/vtvorschau" --presettest </dev/null; rc=$?
# film list without a mouse: arrow keys, space bar, VoiceOver
VT_TEST_DATEN=$D "$R/vtvorschau" --tastentest </dev/null || rc=1
rm -rf "$D"; exit $rc
