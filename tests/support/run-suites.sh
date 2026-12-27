#!/bin/bash
# All desktop checks use the same keyboard focus. Keep them serial.
set -eu
exe=$1
shift
export VEIN_TEST_DRIVERS
VEIN_TEST_DRIVERS=$(mktemp -d "$PWD/build/drivers.XXXXXXXX")
trap 'rm -rf "$VEIN_TEST_DRIVERS"' EXIT

for script in "$@"; do
    echo "Running $script"
    TIMEFORMAT="Elapsed $script %3Rs"
    time /bin/bash "$script" "$exe" || {
        status=$?
        echo "Failed $script" >&2
        exit "$status"
    }
done
