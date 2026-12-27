#!/bin/bash
set -eu

export VEIN_TEST_HOME
VEIN_TEST_HOME=$(mktemp -d)
trap 'rm -rf "$VEIN_TEST_HOME"' EXIT

for phase in first restart; do
    VEIN_SEARCH_PHASE=$phase /bin/bash tests/support/run-app.sh "$1" tests/SearchTest.m
done
