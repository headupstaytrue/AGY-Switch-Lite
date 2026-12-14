#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-build}" in build|test) ;; *) echo 'Usage: ./build.sh [test]' >&2; exit 2 ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/agy-lite.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
sources=(Appearance.swift Callback.swift LiteCLI.swift Subscription.swift TokenUsage.swift main.swift)
cp -X "${sources[@]}" Info.plist Tests.swift "$work/"
mkdir -p build
out="$PWD/build"
cd "$work"
flags=(-target arm64-apple-macosx14.0 -enable-bare-slash-regex -swift-version 5)
swiftc "${flags[@]}" -D CHECKS "${sources[@]}" Tests.swift -o checks
if [[ ${1:-build} == test ]]; then
    ./checks
    cp -X gauges.png preview.png "$out/"
    exit 0
fi
app='AGY Switch Lite.app'
mkdir -p Switch.iconset "$app/Contents/MacOS" "$app/Contents/Resources"
./checks --icons
iconutil -c icns Switch.iconset -o "$app/Contents/Resources/Switch.icns"
cp Info.plist "$app/Contents/"
swiftc "${flags[@]}" -Osize "${sources[@]}" -o "$app/Contents/MacOS/AGYSwitch"
codesign -s - "$app"
codesign --verify --strict --deep "$app"
if [[ -e "$out/$app" || -L "$out/$app" ]]; then
    echo 'Move the previous app out of build/ before rebuilding.' >&2
    exit 1
fi
mv "$app" "$out/"
