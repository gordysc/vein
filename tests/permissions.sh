#!/bin/bash
set -eu

plist="$(dirname "$(dirname "$1")")/Info.plist"
for key in NSCameraUsageDescription NSMicrophoneUsageDescription; do
    test -n "$(plutil -extract "$key" raw "$plist")"
done
bash tests/support/run-app.sh "$1" tests/PermissionsTest.m
