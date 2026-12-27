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
