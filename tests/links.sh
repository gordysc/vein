#!/bin/bash
set -eu

plist="$(dirname "$(dirname "$1")")/Info.plist"
type=CFBundleURLTypes.0
test "$(plutil -extract "$type.CFBundleTypeRole" raw "$plist")" = Viewer
test "$(plutil -extract "$type.CFBundleURLSchemes.0" raw "$plist")" = http
test "$(plutil -extract "$type.CFBundleURLSchemes.1" raw "$plist")" = https

python3 -B tests/links.py "$1"
