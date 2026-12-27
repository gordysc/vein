#!/bin/bash
# Both Blood commands write compiler output. Give the unit tests their own
# copy of the guest snapshot and cache while the app builds in the original.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/source"
git ls-files -z --cached --others --exclude-standard |
    tar -cf - --null -T - | tar -xf - -C "$work/source"
(
    cd "$work/source"
    export XDG_CACHE_HOME="$work/cache"
    make -f Makefile test/blood
) >"$work/blood.log" 2>&1 &
unit_pid=$!

result=0
TIMEFORMAT='Elapsed build %3Rs'
time make -f Makefile app/build || result=$?
wait "$unit_pid" || result=$?
cat "$work/blood.log"
exit "$result"
