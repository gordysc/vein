#!/bin/bash
# All desktop checks use the same keyboard focus. Keep them serial.
set -eu
exe=$1
shift
export VEIN_TEST_DRIVERS
VEIN_TEST_DRIVERS=$(mktemp -d "$PWD/build/drivers.XXXXXXXX")
trap 'rm -rf "$VEIN_TEST_DRIVERS"' EXIT

run() {
    local TIMEFORMAT="Elapsed $1 %3Rs"
    time /bin/bash "$1" "$exe" || {
        local status=$?
        echo "Failed $1" >&2
        return "$status"
    }
}

# Packaging reads the signed bundle and builds in a separate checkout. It
# needs no desktop. Join it after the first suite, even on failure, and keep
# its diagnostics together so they cannot interrupt a desktop failure report.
package_pid=
for script in "$@"; do
    if [[ "$script" == tests/package.sh && "$script" != "$1" ]]; then
        echo "Running $script"
        (unset VEIN_TEST_DRIVERS; run "$script") >"$VEIN_TEST_DRIVERS/package.log" 2>&1 &
        package_pid=$!
        break
    fi
done
for script in "$@"; do
    if [[ "$script" == tests/package.sh && -n $package_pid ]]; then continue; fi
    echo "Running $script"
    result=0
    run "$script" || result=$?
    if [[ -n $package_pid && "$script" == "$1" ]]; then
        wait "$package_pid" || result=$?
        cat "$VEIN_TEST_DRIVERS/package.log"
    fi
    if ((result)); then exit "$result"; fi
done
