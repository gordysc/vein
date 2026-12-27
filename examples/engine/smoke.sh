#!/bin/sh
set -eu
cd "$(dirname "$0")"

mkdir -p .blood
work=$(mktemp -d .blood/smoke.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
./build.sh "$work/engine"

xcrun lipo -verify_arch arm64 "$work/engine"
xcrun vtool -show-build "$work/engine" | grep -E 'minos 15\.0$'
output=$(HOME="$PWD/$work" "$work/engine")
printf '%s\n' "$output"
test "$output" = 'PASS: title received, view rendered and closed'
