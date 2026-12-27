"""Measure three fresh sessions in an isolated, offline macOS guest."""

import argparse
import os
import re
import subprocess
import sys
import tempfile
import threading
from collections import defaultdict
from statistics import median
from urllib.parse import urlsplit

from sites import Site, serve


def switches(samples):
    if len(samples) != 100:
        raise ValueError("expected 100 switches")
    return median(samples), sorted(samples)[94]


def launch(executable, env, phase, metrics):
    command = ["bash", "tests/support/run-app.sh", executable, "tests/journeys/workload.m"]
    step = f"prepare {phase}"
    print(step, flush=True)
    with subprocess.Popen(command, env=dict(env, WORKLOAD_PHASE=phase),
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as process:
        # Keep framework diagnostics and paths out of the report.
        for raw in process.stdout:
            line = raw.rstrip().decode("utf-8", errors="replace")
            if line.startswith("Journey: "):
                step = line[len("Journey: "):]
            elif line.startswith("FAILED: "):
                step = line[len("FAILED: "):]
            elif line == "Vein test timed out":
                step += " (process timed out)"
            else:
                match = re.fullmatch(r"Metric (\w+) (\d+\.\d+)", line)
                if match:
                    metrics[match[1]].append(float(match[2]))
    if process.returncode:
        sys.exit(f"FAILED: {step} (exit {process.returncode})")


def trial(executable, stall):
    release = threading.Event()

    class Reports(Site):
        def do_GET(self):
            if not re.fullmatch(r"/([1-9]|[12]\d|30)", self.path):
                return self.reply(status=404)
            if stall and self.path == "/1":
                release.wait(30)
                return
            self.reply(f"""<!doctype html><title>{self.path}</title>
                <style>ol {{display:grid;grid-template-columns:repeat(3,1fr);gap:1em}}</style>
                <h1>Inventory {self.path}</h1><label>Filter <input type=search></label>
                <ol></ol><script>
                const list = document.querySelector('ol');
                for (let i = 1; i <= 100; i++) {{
                  const item = document.createElement('li');
                  item.textContent = 'Item {self.path}/' + i;
                  list.append(item);
                }}
                </script>""")

    metrics = defaultdict(list)
    with tempfile.TemporaryDirectory() as home, serve(Reports) as url:
        env = {k: v for k, v in os.environ.items() if not k.startswith("VEIN_TEST_")}
        env.update(VEIN_TEST_TIMEOUT="120", VEIN_TEST_HOME=home, DESK_PORT=str(urlsplit(url).port))
        try:
            launch(executable, env, "browse", metrics)
            launch(executable, env, "restore", metrics)
        finally:
            release.set()
    if len(metrics["peak"]) != 3 or any(len(metrics[k]) != 1 for k in
                                        ("launch", "restore", "restored", "closed")):
        raise ValueError("incomplete time or RSS measurements")
    return (metrics["launch"][0], metrics["restore"][0], *switches(metrics["switch"]),
            max(metrics["peak"]), metrics["restored"][0], metrics["closed"][0])


def report(label, values):
    print(label, " ".join(f"{v:.2f}" for v in values), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--stall", action="store_true", help="exercise the first tab timeout")
    args = parser.parse_args()
    if subprocess.check_output(["sysctl", "-n", "kern.hv_vmm_present"]).strip() != b"1":
        sys.exit("Run only in an isolated offline guest")
    print("ms: launch restore switch-median switch-p95 | Vein RSS MiB: peak restored closed")
    runs = []
    for i in range(1, 4):
        try:
            runs.append(trial(args.executable, args.stall))
        except ValueError as error:
            sys.exit(f"FAILED: run {i} ({error})")
        report(f"Run {i}", runs[-1])
    report("Median", map(median, zip(*runs)))


if __name__ == "__main__":
    main()
