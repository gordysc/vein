#!/bin/bash
set -eu

otool -L "$1" | grep -q '/System/Library/Frameworks/WebKit.framework/'
python3 -B tests/privacy/test_artifacts.py
python3 -B tests/privacy/test_switching.py
unset VEIN_TEST_HOME
python3 -B tests/privacy/sites.py bash tests/support/run-app.sh "$1" tests/privacy/Boundaries.m
