"""Opens and closes Vein windows. Run only in a disposable offline macOS guest."""

import argparse
import os
import re
import subprocess
import sys
from urllib.parse import urlsplit

from sites import sites


def launch(test, desk, **options):
    env = {k: v for k, v in os.environ.items() if not k.startswith("VEIN_TEST_")}
    env.update(VEIN_TEST_TIMEOUT="120", DESK_PORT=str(urlsplit(desk).port), **options)
    print(f"Journey: compile {test} driver and prepare the test app", flush=True)
    command = ["bash", "tests/support/run-app.sh", args.executable, f"tests/journeys/{test}.m"]
    # Framework diagnostics can contain private paths. Report test labels only.
    with subprocess.Popen(command, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT) as process:
        for raw in process.stdout:
            line = raw.rstrip()
            if (re.fullmatch(rb"(Journey|FAILED): [A-Za-z0-9 (),-]{1,150}", line)
                    or re.fullmatch(rb"Launch to start page: [0-9]+ ms", line)
                    or re.fullmatch(rb"Round \d+: Vein RSS [\d.]+ MiB, closed views still alive \d+", line)
                    or line in (b"Vein test timed out", b"No Vein window after launch",
                                b"Test preferences domain already exists",
                                b"Refusing to test in your home directory")
                    or re.fullmatch(rb"Vein test failed \(exit -?\d+\)", line)):
                print(line.decode("ascii"), flush=True)
    if process.returncode:
        sys.exit(f"Failed Vein {test} (exit {process.returncode})")


tests = ("journey", "tabs", "upgrade")
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("executable")
parser.add_argument("test", choices=(*tests, "all"), nargs="?", default="all")
args = parser.parse_args()
if subprocess.check_output(["sysctl", "-n", "kern.hv_vmm_present"]).strip() != b"1":
    sys.exit("Run only in an isolated offline guest")

for test in tests if args.test == "all" else (args.test,):
    if test == "upgrade":
        from upgrade import exercise
        try:
            exercise(launch)
        except (OSError, ValueError, TypeError, KeyError, ImportError) as error:
            # Exceptions from the filesystem or plist decoder can contain
            # temporary paths or profile values. Keep only the step and type.
            sys.exit(f"FAILED: upgrade fixture or profile ({type(error).__name__})")
    else:
        with sites() as (desk, identity):
            launch(test, desk, IDENTITY_PORT=str(urlsplit(identity).port))
    print(f"Passed Vein {test}", flush=True)
