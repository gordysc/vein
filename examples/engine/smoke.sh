#!/bin/sh
set -eu
cd "$(dirname "$0")"

mkdir -p .blood
work=$(mktemp -d .blood/smoke.XXXXXXXX)
trap 'rm -rf "$work"' EXIT

# macOS can write WebKit preferences through cfprefsd outside both home
# overrides. Give this run its own domain and never reuse an existing one.
name=vein-engine-${work##*.}
plist="$HOME/Library/Preferences/$name.plist"
if [ -e "$plist" ] || [ -L "$plist" ] || /usr/bin/defaults read "$name" >/dev/null 2>&1; then
    echo "Smoke test preferences domain already exists" >&2
    exit 1
fi
cleanup() {
    rm -rf "$work"
    if /usr/bin/defaults read "$name" >/dev/null 2>&1; then
        /usr/bin/defaults delete "$name"
        # defaults can leave an empty plist behind.
        if [ -f "$plist" ] && [ "$(/usr/bin/plutil -convert json -o - "$plist")" = '{}' ]; then
            rm -f "$plist"
        fi
    fi
}

./build.sh "$work/$name"
xcrun lipo -verify_arch arm64 "$work/$name"
xcrun vtool -show-build "$work/$name" | grep -E 'minos 15\.0$'
trap cleanup EXIT
output=$(HOME="$PWD/$work" CFFIXED_USER_HOME="$PWD/$work" "$work/$name")
printf '%s\n' "$output"
test "$output" = 'PASS: title received, view rendered and closed'
