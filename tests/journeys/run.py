"""Opens and closes Vein windows. Run only on a dedicated, isolated local desktop."""

import argparse
import os
import re
import subprocess
import sys
from urllib.parse import urlsplit

from sites import sites

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("executable")
parser.add_argument("test", choices=("journey", "tabs", "all"), nargs="?", default="all")
args = parser.parse_args()

for test in ("journey", "tabs") if args.test == "all" else (args.test,):
    with sites() as (desk, identity):
        env = {k: v for k, v in os.environ.items() if not k.startswith("VEIN_TEST_")}
        env.update(VEIN_TEST_TIMEOUT="120", DESK_PORT=str(urlsplit(desk).port),
                   IDENTITY_PORT=str(urlsplit(identity).port))
        print(f"Journey: compile {test} driver and prepare the test app", flush=True)
        command = ["bash", "tests/support/run-app.sh", args.executable, f"tests/journeys/{test}.m"]
        # Framework diagnostics can contain private paths. Report test labels only.
        with subprocess.Popen(command, env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as process:
            for raw in process.stdout:
                line = raw.rstrip()
                if (line.startswith((b"Journey: ", b"FAILED: ", b"Launch to start page: ", b"Round "))
                        or line in (b"Vein test timed out", b"No Vein window after launch",
                                    b"Test preferences domain already exists",
                                    b"Refusing to test in your home directory")
                        or re.fullmatch(rb"Vein test failed \(exit -?\d+\)", line)):
                    print(line.decode("utf-8", errors="replace"), flush=True)
        if process.returncode:
            sys.exit(f"Failed Vein {test} (exit {process.returncode})")
        print(f"Passed Vein {test}", flush=True)
