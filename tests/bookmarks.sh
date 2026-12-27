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
    if [ "$phase" = folders ]; then
        # Start a separate V1 profile without using the current writer.
        export VEIN_TEST_HOME="$VEIN_TEST_HOME/legacy"
        python3 -B - <<'PY'
import os
from pathlib import Path
import plistlib
from uuid import uuid4

directory = Path(os.environ["VEIN_TEST_HOME"]) / "Library/Application Support/Vein"
directory.mkdir(parents=True, mode=0o700)
page = os.environ["VEIN_NAV_URL"] + "/p0/"
rows = [{"title": "Zürich", "url": page}, {"title": "Second", "url": page + "#two"}]
profile = {"version": 1, "store": str(uuid4()).upper(), "records": {"bookmarks.items.v1": rows}}
for name in ("profile.plist", "recovery.plist"):
    (directory / name).write_bytes(plistlib.dumps(profile, fmt=plistlib.FMT_BINARY))
PY
    fi
    VEIN_BOOKMARK_PHASE=$phase /bin/bash tests/support/run-app.sh "$1" tests/Bookmarks.m
done
