# Local browsing journeys

**Run the app automation and desktop checklist only on a dedicated, isolated
local desktop.** The suite opens and closes real Vein windows, can take focus
and sends clicks and keystrokes to those windows. A temporary profile isolates
browsing data but leaves the desktop shared. Defer these checks until an
isolated desktop is available and approved. Do not use a remote runner.

Use an Apple silicon Mac with the [build prerequisites](../README.md) and
Xcode's Python 3. Run commands from the checkout root. Only loopback
requests are needed. The fixture uses two temporary ports on 127.0.0.1.
The ports give separate origins for web storage. Cookies are shared across
ports, so the demo session cookie is scoped to `/desk/`.
Run this suite separately from `make test` and CI. Neither runs the
journey drivers or their fixture checks.

Run `python3 -B tests/journeys/test_sites.py -v` to check the servers alone.
This checks redirects, accepted and rejected forms, cookie requirements,
the attachment and logout revocation. It does not exercise Vein.

## App automation

Build from the checkout root and run the following commands. The runner starts
two fresh sites and a separate copy of Vein with a temporary home for each
test. Append `journey` or `tabs` to the last command to isolate a failure.
Each wait allows ten seconds and the launcher allows two minutes per app.
A failed assertion or timeout returns a nonzero exit code. The last
`Journey` line names the step. The runner omits raw compiler and WebKit
diagnostics because they can contain private paths.

```sh
make build
python3 -B tests/journeys/run.py build/Vein.app/Contents/MacOS/Vein
```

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

## Historical measurements

These measurements describe an earlier integration. They do not verify the
current drivers or the latest recovery and media changes.

On 2026-12-27, three runs from a clean export of `2b23095` passed both
drivers on a Mac15,9 with an Apple M3 Max, 128 GiB RAM, macOS 27.3
(26C62), Xcode 27.3 and Blood 0.0.25. This local integration combined
main `8be9046`, error recovery `3f65f94`, transfers and popup handling
`5e50173` and media `d90fae2`. Each run used fresh profiles and ports.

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

Record the commit, hardware, RAM, macOS, Xcode and Blood versions, launch
time, all six samples and the last step on failure. Repeat on the same
idle machine if the later samples keep increasing or the test hangs. Check
whether closed views accumulate and inspect Vein in Instruments if needed.
Track reproducible growth, hangs or broken journey steps as release blockers
before shipping. Share only the fixed test labels and measurements.

## Desktop checklist

On the dedicated, isolated local desktop, use a disposable macOS account
with an empty Vein profile and an empty download directory. Do not enter
credentials. Start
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
