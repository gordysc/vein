#!/bin/bash
set -eu

plist="$(dirname "$(dirname "$1")")/Info.plist"
for key in NSCameraUsageDescription NSMicrophoneUsageDescription; do
    test -n "$(plutil -extract "$key" raw "$plist")"
done
home=$(mktemp -d)
trap 'chmod -R u+w "$home" && rm -rf "$home"' EXIT
VEIN_TEST_HOME="$home" bash tests/support/run-app.sh "$1" tests/PermissionsTest.m
