# Thirty-tab workload

Run this separately from the [browsing journeys](journeys.md) and CI. Use
the same dedicated, offline macOS guest with loopback and a logged-in
desktop. The driver opens real windows. Never run it on a shared desktop.

## Reproduce the measurement

From a clean checkout with the local launcher installed, record the source
commit and tree on the host. The launcher copies files without Git history.

```sh
git status --porcelain
git show -s --format='%H%n%P%n%T' HEAD
~/.local/bin/vein-vm bash -ec '
  sw_vers
  sysctl hw.ncpu hw.memsize machdep.cpu.brand_string
  python3 --version
  clang --version | head -1
  xcrun --show-sdk-version
  plutil -extract CFBundleVersion raw /System/Library/Frameworks/WebKit.framework/Resources/Info.plist
  make build
  python3 -B tests/journeys/test_workload.py -v
  python3 -B tests/journeys/workload.py build/Vein.app/Contents/MacOS/Vein
'
```

The tests include a real stalled response on the first inventory page.
They require the driver to exit unsuccessfully with
`FAILED: open tab 1 (timed out)`. Each asynchronous wait has ten seconds.
The app harness also kills a stuck process after 120 seconds. On failure
the runner prints the last step and exits without a three-run summary.
It omits raw compiler and WebKit diagnostics.

## What each run measures

Use one build for three consecutive runs. Each starts with a fresh home,
preferences domain and loopback port. The two launches within a run share
that profile and site.

1. Measure **launch** from process start until the local start page is
   loaded and visible. Enable restore. Navigate the first tab and open
   29 more in the foreground, waiting for each numbered inventory report.
   Each page builds 100 items in a CSS grid with JavaScript.
2. Starting at tab 30, advance seven places with wraparound 100 times.
   Time each selection from the call to Vein through the JavaScript
   callback that verifies the destination and grid layout. Check the
   selected view is visible and attached. This measures responsiveness
   through WebKit, excluding physical input and display presentation.
   Use the mean of sorted samples 50 and 51 for the median and sample 95
   for p95 (one-based nearest rank).
3. Close tabs 30, 29 and 28. Reopen them in reverse order through Vein,
   verify each destination and quit Vein with tab 30 selected. Leave the
   window open at Quit so the session includes it on both V1 and V2.
4. Measure **restore** from the next process start until the strip has
   30 tabs and the selected report passes the same JavaScript probe.
   Leave background tabs alone so deferred loading in V2 can be measured.
   Both startup times include test library initialization. Compilation,
   signing and preparing the app copy are outside the timers.
5. Sample **restored** RSS one second later. Close the first 29 tabs,
   wait one second, recheck tab 30 and sample **closed** RSS. **Peak**
   is the larger Mach resident high-water mark across the two processes
   up to the last sample in each, before window teardown. All sizes are
   Vein process RSS in MiB. They exclude WebKit content, network and GPU
   processes. Helper memory is unavailable here because the driver cannot
   reliably attribute shared processes. Never substitute zero or a
   system-wide total.

## V1 baseline and V2 limits

On 2026-12-27 the focused, headless Tart guest ran the command above
on V1 app source `3a58d33524b57f0ffd966abdf858ee9893d3e326` plus the
workload and its documentation. The clean checkout was
`ed13ebf0c3fd0f51bca6f268468cac77f3e9c227`, tree
`01a0e0da07ba0802c53a643340af14ea5066713f`. Both tests passed.
The Apple M3 Max guest had six virtual CPUs, 8 GiB RAM, arm64 macOS
15.7.7 (24G720), WebKit 20621.3.11.11.3, Blood 0.0.25, Apple Clang
17.0.0, macOS SDK 15.5 and Python 3.9.6.

| Run | Launch ms | Restore ms | Switch median ms | Switch p95 ms | Peak MiB | Restored MiB | Closed MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1474.29 | 1902.49 | 6.77 | 19.27 | 104.92 | 100.17 | 98.09 |
| 2 | 1359.86 | 2256.81 | 6.54 | 7.69 | 105.20 | 94.83 | 92.62 |
| 3 | 1355.57 | 1728.65 | 6.22 | 7.15 | 104.64 | 94.05 | 92.20 |
| Median | 1359.86 | 1902.49 | 6.54 | 7.69 | 104.92 | 94.83 | 92.62 |
| V2 upper limit | 1640 | 2290 | 7.9 | 9.3 | 116 | 105 | 102 |

For #81 and #83 use the same workload, guest configuration, toolchain and
build sequence. Record the exact V2 revision and tree. Compare the printed
median of each column across three complete runs with its fixed upper
limit. A higher median in **any** column fails the comparison. Keep all
three rows, including outliers. For example, run 1's p95 was more than
twice run 2's. Using the median of the three p95s keeps a single spike
from deciding the result. Restore also varied more than memory. Allow 20%
over baseline medians for time and 10% for RSS, rounded up to the next
10 ms for startup, 0.1 ms for switches and 1 MiB for memory. These are
regression budgets for this setup, not confidence intervals.

Report any timeout, missing required metric or interrupted run as
incomplete with the failing step. Investigate it before repeating the
entire batch. If a median exceeds a limit, report the failure and repeat
on the same idle setup to investigate variation. Keep the original result.
If the OS, WebKit or guest resources change, repeat V1 on the new setup
and agree on new limits before measuring V2 there.

## Deferred restore comparison (#81)

On 2026-12-27 the same focused guest configuration and toolchain ran the
command above on the clean V2 checkout
`838e2f03423add0c8f7b0ef057db153c38c98b4b`, tree
`8bb26be4b22baafd3183c5d8bfc8b9108fc3a1e2`. This included multi-window
recovery, tab moves and tab search. Both workload tests passed.

| Run | Launch ms | Restore ms | Switch median ms | Switch p95 ms | Peak MiB | Restored MiB | Closed MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1369.87 | 1460.81 | 6.68 | 7.85 | 103.27 | 85.64 | 84.31 |
| 2 | 1401.65 | 1518.50 | 6.54 | 7.37 | 104.06 | 85.39 | 84.09 |
| 3 | 1354.86 | 1450.67 | 6.65 | 7.64 | 104.52 | 85.25 | 83.95 |
| Median | 1369.87 | 1460.81 | 6.65 | 7.64 | 104.06 | 85.39 | 84.09 |

All seven medians were within the V1-based limits. The selected report
was usable 441.68 ms sooner at the median. Median Vein RSS after restore
fell by 9.44 MiB. Launch and median switch time rose by 10.01 ms and
0.11 ms respectively. The switch sequence covers already loaded tabs.
These measurements exclude WebKit helper processes.
