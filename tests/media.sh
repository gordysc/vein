#!/bin/bash
set -eu
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
clang -fobjc-arc -framework Foundation -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    tests/support/MediaVideo.m -o "$dir/clip"
"$dir/clip" "$dir/grey.mp4"
VEIN_TEST_TIMEOUT=75 python3 tests/support/media.py "$dir/grey.mp4" bash tests/support/run-app.sh "$1" tests/Media.m
