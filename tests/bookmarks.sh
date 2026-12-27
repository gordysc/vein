#!/bin/bash
set -eu

if [ "$#" = 1 ]; then
    echo 'Bookmark stage history'
    VEIN_BOOKMARK_PHASE=history python3 -B tests/navigation.py /bin/bash tests/support/run-app.sh "$1" tests/Bookmarks.m
    export VEIN_TEST_HOME
    VEIN_TEST_HOME=$(mktemp -d)
    trap 'rm -rf "$VEIN_TEST_HOME"' EXIT
    python3 -B tests/navigation.py /bin/bash "$0" "$1" relaunch
    exit
fi

for phase in save reopen deleted folders nested; do
    echo "Bookmark stage $phase"
    VEIN_BOOKMARK_PHASE=$phase /bin/bash tests/support/run-app.sh "$1" tests/Bookmarks.m
done
