#!/bin/bash
# Presets, languages, file names, folders and Trash at the app's model, without windows and without encoding (~10 s).
# Run "swift build -c release" first.
R="$(cd "$(dirname "$0")/.." && pwd)/.build/release"
D=$(mktemp -d); VT_TEST_DATEN=$D "$R/vtvorschau" --presettest </dev/null; rc=$?; rm -rf "$D"; exit $rc
