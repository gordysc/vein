#!/bin/bash
set -eu

contents=$(dirname "$(dirname "$1")")
plist="$contents/Info.plist"
plutil -lint "$plist"
test "$(plutil -extract CFBundleIdentifier raw "$plist")" = org.gordysc.vein
test "$contents/MacOS/$(plutil -extract CFBundleExecutable raw "$plist")" = "$1"
test -x "$1"
icon=$(plutil -extract CFBundleIconFile raw "$plist")
cmp assets/icons/vein.icns "$contents/Resources/$icon"
for asset in assets/start.html assets/icons/png/256x256.png; do
    bundled="$contents/Resources/${asset##*/}"
    if test -f "$asset"; then
        cmp "$asset" "$bundled"
    else
        test ! -e "$bundled"
    fi
done
codesign --verify --strict "$contents/.."
