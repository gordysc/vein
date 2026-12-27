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
        env = {k: v for k, v in os.environ.items() if not k.startswith("VEIN_TEST_")}
        env.update(VEIN_TEST_TIMEOUT="120", DESK_PORT=str(urlsplit(desk).port),
                   IDENTITY_PORT=str(urlsplit(identity).port))
        print(f"Journey: build and launch {test} driver", flush=True)
        command = ["bash", "tests/support/run-app.sh", args.executable, f"tests/journeys/{test}.m"]
        # Framework diagnostics can contain private paths. Report test labels only.
        with subprocess.Popen(command, env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as process:
            for line in process.stdout:
                if line.startswith((b"Journey: ", b"FAILED: ", b"Launch to start page: ",
                                    b"Round ", b"Vein test timed out")):
                    print(line.decode("utf-8", errors="replace").rstrip(), flush=True)
        if process.returncode:
            sys.exit(f"Failed Vein {test} (exit {process.returncode})")
        print(f"Passed Vein {test}", flush=True)
