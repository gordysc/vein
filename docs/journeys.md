# Local browsing journeys

**Run the suite only inside a dedicated, isolated local macOS guest.**
The drivers open and close real Vein windows, take focus and send clicks
and keystrokes. A temporary profile isolates browsing data but leaves the
desktop shared. Keep the host desktop and remote runners out of these tests.

The guest needs a logged-in desktop session, the Apple silicon
[build prerequisites](../README.md) and Python 3. The two fixture sites
listen only on temporary ports on 127.0.0.1. No internet access is needed.
The ports give separate origins for web storage. Cookies are shared across
ports, so the demo session cookie is scoped to `/desk/`.
Run these checks separately from `make test` and CI.

For launch, restore, switch latency and memory comparisons, run the
separate [thirty-tab workload](workload.md).

## App automation

The reference setup uses `vein-vm`, a local launcher installed separately
from this repository. It snapshots the checkout and runs the quoted commands
in a disposable offline guest. From the checkout root on a Mac with this
launcher configured, run the following command.

```sh
vein-vm bash -c '
  set -eu
  python3 -B tests/journeys/test_sites.py -v
  make build
  python3 -B tests/journeys/run.py build/Vein.app/Contents/MacOS/Vein
'
```

`test_sites.py` checks the fixtures alone, including
rejected forms, cookie requirements, the attachment and logout revocation.
The app runner starts two fresh sites and a separate copy of Vein with a
temporary home for each test. To isolate a failure, pass `journey` or
`tabs` as a separate argument after the executable path.

Each wait allows ten seconds and the launcher allows two minutes per app.
A failed assertion or timeout returns a nonzero exit code. The last
`Journey` line names the step. The runner omits raw compiler and WebKit
diagnostics because they can contain private paths.

- `journey` checks the redirect, opens the sign-in popup with an AppKit
  click and types the synthetic name using key events in that window.
  It checks separate local storage, popup closure and the authenticated form
  redirect. It verifies the fetched inventory values and rendered column
  positions, plays a silent WAV and follows a fragment link that scrolls
  without a reload.
  It compares the downloaded CSV bytes, then confirms that sign-out removes
  the session cookie and revokes access. It substitutes a disposable path
  for the native save destination picker. Uploads have separate coverage in
  `tests/transfers.sh`. Trackpad scrolling stays on the desktop checklist.
- `tabs` measures process start to the loaded start page, including test
  library startup. Each of ten rounds opens three foreground tabs in turn,
  follows a redirect in each, navigates each again and closes them in reverse
  order. The original tab must remain selected after each round. The driver
  reports Vein process resident memory and weakly tracked closed views after
  a one-second pause before cycling and after each pair of rounds. Memory
  excludes WebKit helper processes. Compare the later samples to distinguish
  startup costs from ongoing growth.

## Reference run in the offline VM

On 2026-12-27, the fixture checks and both drivers passed on unpublished
local revision `c2ec54a`. It combined main `223b07f` with page recovery
`5a5c497`. The journey files are unchanged since that run. The results
predate the latest changes to the app.
The disposable arm64 guest ran macOS 15.7.7 (24G720) with six virtual CPUs
and 8 GiB RAM on an Apple M3 Max. The guest used Blood 0.0.25, Apple Clang
17.0.0, the macOS 15.5 SDK and Python 3.9.6. The VM ran headlessly with
host audio, clipboard and USB sharing disabled. The audio check verifies
playback through WebKit, without checking speaker output.

Three consecutive runs used the same build with fresh profiles and ports.
All memory columns show Vein process RSS in MiB.

| Run | Launch (ms) | Initial | Round 2 | Round 4 | Round 6 | Round 8 | Round 10 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1402 | 86.2 | 89.7 | 90.1 | 90.3 | 90.5 | 86.2 |
| 2 | 1309 | 86.3 | 90.6 | 91.1 | 86.9 | 90.2 | 90.3 |
| 3 | 1309 | 86.2 | 89.7 | 90.1 | 86.0 | 89.4 | 89.6 |

All 90 tab closures completed. Each checkpoint showed zero closed views
still alive. Final RSS ranged from unchanged to 4.0 MiB above the initial
sample. The later rounds showed no sustained growth or hangs.

An earlier run failed at sign-out when the downloads shelf changed the
page height. The driver now scrolls the button into view and waits for
WebKit and AppKit to agree on the viewport height before clicking.
Five additional sign-in through sign-out runs passed after the three
runs above. No release blockers remained in these checks.

## Historical measurements

These measurements describe an earlier integration outside the VM.
They do not verify the current drivers or the latest recovery and media changes.

On 2026-12-27, both drivers passed three times from a clean export of
unpublished local revision `2b23095`. The Mac15,9 had an Apple M3 Max
and 128 GiB RAM. It ran macOS 27.3 (26C62), Xcode 27.3 and Blood 0.0.25.
Each run used fresh profiles and ports.

| Run | Launch (ms) | Initial RSS (MiB) | Round 2 | Round 4 | Round 6 | Round 8 | Round 10 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 934 | 99.6 | 107.5 | 111.9 | 112.1 | 108.5 | 108.3 |
| 2 | 789 | 106.2 | 113.1 | 107.4 | 111.8 | 107.9 | 112.3 |
| 3 | 840 | 104.2 | 111.2 | 109.6 | 105.8 | 106.2 | 106.4 |

All 90 tab closures completed. No closed views remained at any sample.
RSS finished 2.2 to 8.7 MiB above launch, with no sustained rise across
the later rounds. No hangs or release blockers appeared in these journeys.
The desktop checklist remains manual.

## Recording a run

Record the commit, hardware, RAM, macOS, compiler and Blood versions, launch
time, all six samples and the last step on failure. Repeat on the same
idle machine if the later samples keep increasing or the test hangs. Check
whether closed views accumulate and inspect Vein in Instruments if needed.
Track reproducible growth, hangs or broken journey steps as release blockers
before shipping. Share only the fixed test labels and measurements.

## Desktop checklist

The headless guest cannot verify physical input or the native save dialog.
Defer this checklist until a dedicated, isolated local desktop is approved
for interactive use. Inside that desktop, use a disposable macOS account
with an empty Vein profile and an empty download directory. Do not enter
credentials. From the checkout root start
`python3 -B tests/journeys/sites.py` and keep it running.

1. Open the printed URL in Vein. Click **Sign in with demo identity**.
   Check that the new tab gets focus and shows a different port. Type
   `demo` into the form and press Return. The tab should close and focus
   should return to Inventory with **notebook** and **3** in separate columns.
2. Play the silent quarter-second WAV and check that the controls respond.
   Click **View report**. Check that the address ends in `#report`, scroll
   up with the trackpad, then scroll back down.
3. Choose **Save CSV**. Check the native destination prompt, save
   `vein-report.csv` in the disposable directory and check for two lines,
   `item,count` and `notebook,3`. Choose **Sign out**. Confirm **Signed out**,
   then revisit `/desk/` on that port and check that Inventory stays inaccessible.

Quit Vein, press Control-C in the fixture terminal and discard the test account.
