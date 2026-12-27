#!/bin/sh
set -eu
cd "$(dirname "$0")"

output=${1:-.blood/engine}
mkdir -p "$(dirname "$output")"
MACOSX_DEPLOYMENT_TARGET=15.0 blood build --target macos-arm64 -o "$output"
