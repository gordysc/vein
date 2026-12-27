#!/bin/bash
set -eu

python3 -B tests/tabs.py "$1" tests/TabsTest.m
/bin/bash tests/support/run-app.sh "$1" tests/TabLifecycle.m
