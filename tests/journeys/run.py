"""Run each test in its own Vein process and disposable profile."""

import argparse
import os
import subprocess
import sys
from urllib.parse import urlsplit

from sites import sites

parser = argparse.ArgumentParser()
parser.add_argument("executable")
parser.add_argument("test", choices=("journey", "tabs", "all"), nargs="?", default="all")
args = parser.parse_args()

for test in ("journey", "tabs") if args.test == "all" else (args.test,):
    with sites() as (desk, identity):
        env = os.environ.copy()
        env.pop("VEIN_TEST_HOME", None)
        env.update(VEIN_TEST_TIMEOUT="120", DESK_PORT=str(urlsplit(desk).port),
                   IDENTITY_PORT=str(urlsplit(identity).port))
        result = subprocess.run(["bash", "tests/support/run-app.sh", args.executable,
                                 f"tests/journeys/{test}.m"], env=env)
        if result.returncode:
            sys.exit(f"Failed Vein {test} (exit {result.returncode})")
