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
codesign --verify --strict "$contents/.."
