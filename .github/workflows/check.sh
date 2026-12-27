#!/bin/bash
set -euo pipefail

# make test builds the app first. Keep raw compiler and browser output off CI.
echo 'Building Vein'
make test 2>&1 | awk '
    /^BLOOD_NO_VERDICT_CACHE=1 blood test$/ {
        blood = 1
        print "Running Blood tests"
        fflush()
    }
    blood && /^vein\..+ \(depth [0-9]+, [A-Za-z]+\) (native|vm)$/ {
        sub(/ \(depth [0-9]+, [A-Za-z]+\) (native|vm)$/, "")
        print "Failed " $0
        fflush()
    }
    /^Running tests\/[a-zA-Z0-9_.-]+\.sh$/ {
        blood = 0
        print
        fflush()
    }
'
