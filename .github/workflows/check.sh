#!/bin/bash
set -euo pipefail

# make test builds the app first. Keep raw compiler and browser output off CI.
echo 'Building Vein'
# Read bytes so awk never echoes malformed UTF-8 in a conversion error.
make test 2>&1 | LC_ALL=C awk '
    /^BLOOD_NO_VERDICT_CACHE=1 blood test$/ {
        blood = 1
        print "Running Blood tests"
        fflush()
    }
    blood && /^vein\./ && match($0, / \(depth [0-9]+, [A-Za-z]+\) (native|vm|unprepared)$/) {
        print "Failed " substr($0, 1, RSTART - 1)
        fflush()
    }
    blood && /^refused request:/ {
        print "Blood could not load the tests"
        fflush()
    }
    /^Running tests\/[a-zA-Z0-9_.-]+\.sh$/ {
        blood = 0
        profile = ($0 == "Running tests/profile.sh")
        window = ($0 == "Running tests/window.sh")
        media = ($0 == "Running tests/media.sh")
        print
        fflush()
    }
    profile && /^Profile failure (signin|unavailable|empty|clear|signout) (launch|startup|records|first|second|session|unrelated|clearing|logout|closing) (timeout|assertion|preferences|runner|redaction)$/ {
        print
        fflush()
    }
    window && /^Window (case (Aqua|DarkAqua|fixture)|failure (launch|layout|load|url|focus|title|resources|location|close|quit))$/ {
        print
        fflush()
    }
    media && /^Media failure (playback|escape|button|switch|sheet|navigation|blocked|second|recovery|close)$/ {
        print
        fflush()
    }
'
