#!/bin/bash
set -eu

export VEIN_TEST_HOME
VEIN_TEST_HOME=$(mktemp -d)
trap 'rm -rf "$VEIN_TEST_HOME"' EXIT

for stage in seed check; do
    VEIN_MATCH_STAGE=$stage /bin/bash tests/support/run-app.sh "$1" tests/AddressMatchesTest.m
done
