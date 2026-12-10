#!/bin/sh
set -eu
source=$(cd "$(dirname "$0")" && pwd)
destination=${1:-"$source/build"}
mkdir -p "$destination"
destination=$(cd "$destination" && pwd)
bundle="$destination/Handoff Desk.app"
macos="$bundle/Contents/MacOS"
mkdir -p "$macos"
cache=$(mktemp -d "${TMPDIR:-/tmp}/handoff-module-cache.XXXXXX")
trap 'rm -rf "$cache"' EXIT
cp "$source/Info.plist" "$bundle/Contents/Info.plist"
swiftc -O -module-cache-path "$cache" -target "$(uname -m)-apple-macosx14.0" "$source/Monitor.swift" "$source/DecisionSearch.swift" "$source/DecisionFinderView.swift" "$source/App.swift" -o "$macos/HandoffDesk"
codesign --force --sign - "$bundle"
printf '%s\n' "$bundle"
