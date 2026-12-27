# Local browsing journeys

Use a logged-in Apple silicon Mac with the [build prerequisites](../README.md)
and Xcode's Python 3. Run commands from the checkout root. Only loopback
requests are needed. The fixture uses two temporary ports on 127.0.0.1.
The ports give separate origins for web storage. Cookies are shared across
ports, so the demo session cookie is scoped to `/desk/`.

Run `python3 -B tests/journeys/test_sites.py -v` to check the servers alone.
This checks redirects, accepted and rejected forms, cookie requirements,
the attachment and logout revocation. It does not exercise Vein.

## App automation

Integration is pending. The fixture checks above can run independently.
The following commands require the window test launcher (#4), tab support
(#9), error handling (#8), popup support (#12), transfers (#20) and media
(#24) in the same checkout. No integrated result is recorded yet.

Build from the checkout root and run the following commands. The runner starts
two fresh sites and a separate copy of Vein with a temporary home for each
test. Append `journey` or `tabs` to the last command to isolate a failure.
A failed assertion or timeout returns a nonzero exit code. The last
`Journey` line names the step.

```sh
make build
python3 -B tests/journeys/run.py build/Vein.app/Contents/MacOS/Vein
```

- `journey` checks the redirect, opens the sign-in popup with an AppKit
  click and types the synthetic name using key events in that window.
  It checks separate local storage, popup closure, the authenticated form
  redirect, fetched inventory values, rendered column positions, silent WAV
  playback, fragment navigation without a reload, scrolling, download bytes
  and denied access after sign-out. Only the native file picker is replaced.
- `tabs` measures process start to the loaded start page, including test
  library startup. Each of ten rounds opens three foreground tabs in turn,
  follows a redirect in each, navigates each again and closes them in reverse
  order. The original tab must remain selected after each round. The driver
  reports Vein process resident memory and weakly tracked closed views after
  a one-second pause before cycling and after each pair of rounds. Memory
  excludes WebKit helper processes. Compare the later samples to distinguish
  startup costs from ongoing growth.

## Recording a run

Record the commit, hardware, RAM, macOS, Xcode and Blood versions, launch
time, all six samples and the last step on failure. Repeat on the same
idle machine if the later samples keep increasing or the test hangs. Check
whether closed views accumulate and inspect Vein in Instruments if needed.
Track reproducible growth, hangs or broken journey steps as release blockers
before shipping. Share only the fixed test labels and measurements.

## Desktop checklist

Use a disposable macOS account with an empty Vein profile and an empty
download directory. Do not enter credentials. Start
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
