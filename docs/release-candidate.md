# Verify a Vein release candidate

**HOLD publication until Developer ID signing and notarization are available.**
A local ZIP can exercise the checklist on its build Mac. Never distribute it.
Leave the release tag, uploads, public issue report and release decision to
an authorized maintainer. Keep evidence local during the hold.

For V2, use the same installation and browsing checks and complete
[the V2 upgrade checks](#verify-a-v2-upgrade) before the release decision.

## Check the verification tools

From the repository root on a [build Mac](../README.md#build-and-run), run
`make test`. The packaging test creates a disposable repository, builds a
local ZIP and extracts it into a temporary Applications directory. It checks
that `scripts/candidate.sh` records the matching build on hold and rejects
mismatched inputs without printing a report. This works before the full
browser is integrated. The temporary record is discarded with the fixture.

## Identify the installed copy

Use a disposable Apple silicon Mac or VM running macOS 15 or later, a fresh
account and normal security settings. Keep other Vein copies and personal
profiles off the test desktop. Use only synthetic data and loopback sites.
Do not change the default browser, trust certificates, override Gatekeeper
or inject a test library into the package.

1. Get the full commit from the reviewed build record. Retain its ZIP,
   SHA-256 file and original digest together. Check that the tag used by
   [packaging](packaging.md) resolves to that commit. On the build Mac,
   run `make test` on the same clean revision and retain the result.
2. Verify the checksum and install as described in the packaging guide.
   Before first launch, run the following on the test desktop with the
   matching script, replacing the example values. Keep the sidecar beside
   the ZIP. Keep each run's record in a new private directory outside the
   checkout so it stays out of Git and later packaging runs.

   ```sh
   records=$(mktemp -d "$HOME/Vein-check.XXXXXXXX") &&
     scripts/candidate.sh FULL_COMMIT build/Vein-1.2.3-macos-arm64-local.zip \
       /Applications/Vein.app > "$records/candidate.md"
   ```

3. Stop on error. Check the recorded digest against the original. The script
   compares installed file contents with a fresh extraction, checks signature
   integrity and matches the bundle to the expected revision and version.
   It does not compare extended attributes, link types or all file modes.
   It cannot establish the publisher's identity. Use only trusted packages.
   For a signed candidate use the distribution filename without `-local`.
4. Identify the desktop and fill each applicable row with pass, fail or
   blocked and a short observation. Include the previous version and digest
   for upgrades. Keep separate results for each desktop and WebKit build.
   A new ZIP, including a signed rebuild of the same revision, needs a fresh
   record and full retest.

## Exercise the integrated package

Run this walkthrough only when the tested revision includes the V1 browser
features and the journey fixtures (#26), privacy checks (#27) and quick
start (#29). If a prerequisite is missing, mark the affected checks blocked.
Do not substitute files from another revision.

**Clean Mac without developer tools.** For a signed candidate, follow the
packaging guide for install, launch, upgrade and uninstall. Verify the
bundled start page and a saved setting across the upgrade. Use no Python
fixtures here. Cross-reference the build Mac record for browsing checks.

**Signed builds with site permissions.** Keep camera and microphone checks
pending until a signed package and approved test devices are available.
Follow the [capture checks](packaging.md#release-acceptance-check) separately
from the simulated permissions in #27. Record results for each device and
both together. For builds without site permissions, record why this row
does not apply.

**Build Mac with Xcode's Python 3.** Use the installed app throughout.
Run the loopback fixtures on this desktop from the tested revision.
Keep the servers running across restarts.

1. Start `python3 -B tests/journeys/sites.py` (#26). Walk through
   `docs/quick-start.md` (#29) using the verified ZIP and the printed
   loopback URL in place of public downloads and example sites. Skip
   provider searches and the default browser change. Select **Search Off**
   before entering text. Record deviations and any mismatched instructions.
2. Quit Vein. Use the printed URL in
   `open -a /Applications/Vein.app "URL"` with Vein quit, then running.
   Check that the requested page opens once and existing tabs survive.
3. Type a synthetic multiword query. Check that typing alone does nothing.
   With **Search Off**, submit and check that no provider opens. Keep the
   enabled search pending until it can be tested within the approved network
   scope. When permitted, select Google, submit explicitly and confirm the
   results page matches the query. Record the provider and result without
   the query. Return to **Search Off** and close any results before restart.
4. Follow the desktop checklist in `docs/journeys.md` through **Save CSV**
   on the server from step 1. Verify the inventory and both CSV lines.
   Open several normal tabs, switch and close one. Bookmark the sign-in page.
   Return to Inventory, sign out and check that Inventory is inaccessible.
   Skip the journey's teardown. Keep the account and server for the next steps.
5. Choose session restore, note the order and selected tab, quit with
   Command-Q and reopen. Check the normal tabs, bookmark, search setting,
   and downloaded file. Inventory should remain inaccessible because the
   server revoked the session. Test cookie deletion separately in step 6.
   Repeat with fresh startup selected and check that previous tabs stay closed.
6. Sign in again, confirm access to `/desk/` and clear site data without
   signing out. Keep bookmarks and verify that the bookmark survives. Revisit
   that URL on the same server **before** quitting because the cookie is
   session-only. Check that Inventory is inaccessible then and after restart.
7. In another terminal start the untrusted HTTPS fixture (#6).

   ```sh
   /usr/bin/python3 -B tests/trust_sites.py /bin/bash -c 'echo "$VEIN_TRUST_HTTPS"; read -r'
   ```

   Open the printed URL. Expect a certificate failure without displaying
   the TLS site. Leave system trust unchanged. Open the original HTTP
   sign-in page from step 1 to verify recovery. Press Return in the second
   terminal to stop the HTTPS fixture.
8. With only the keyboard, focus the address, visit the fixture, add and
   switch tabs, bookmark, find text, dismiss dialogs and close a tab.
   Check visible focus, predictable return of focus and no keyboard traps.
9. With distinct normal and private pages open, force quit only the disposable
   Vein instance. Relaunch and check for a recovery choice before loading.
   Restore eligible normal tabs without replaying forms or private pages.
   Repeat and decline recovery. Confirm a fresh window and no prompt loop.
10. In a separate account install the previous test build. Start the step 1
    fixture there, save its page as a bookmark and change a setting. Quit,
    replace the whole app, verify the replacement with the script and relaunch
    in that same account. Confirm the bookmark opens, the setting persists
    and a new change survives restart.
11. Run the candidate walkthrough and evidence checks in `docs/privacy-checks.md`
    (#27) in a separate disposable environment with the same ZIP. Verify private
    state stays separate and disappears after the last private window closes.
    Check cleared records stay gone after restart and unselected data survives.
    Keep distribution checks pending for local packages.

Stop the fixture servers and discard the test environments. Never publish
raw logs, paths, account details, queries or security findings. Follow
[CONTRIBUTING](../CONTRIBUTING.md) for private reporting.

## Verify a V2 upgrade

Use a separate record for each desktop and ZIP. Keep the release on hold
until [V1 is published](https://github.com/gordysc/vein/issues/30).
A synthetic V1 profile can exercise migration during development. The
release check requires the published V1 package and its verified digest.

1. On the build Mac, run `git show -s --format='%H %T' HEAD` at the clean
   reviewed revision. Compare both IDs to the V2 candidate report and the
   [local test record](ci.md#before-merging). The script reads the tree ID
   from the signed bundle and checks its format. Only mark the tree row
   passed after comparing it with the independently recorded test result.
2. Record `make test/all` and three consecutive `make test/journeys` runs
   on that tree in isolated local guests. Check the full-suite timing
   target (#67) and the tab workload limits (#72) against their baselines.
   Retain the V2 journey results (#83) separately from manual package checks.
3. With the signed distribution ZIP, use separate clean and upgrade
   environments on each macOS version. Follow the clean installation check without
   developer tools. In the upgrade account, seed the published V1 with
   synthetic bookmarks, visits, a recoverable regular session and Search
   Off. Quit, preserve a disposable backup and replace the app. Verify the
   candidate before launch. Check that the choices and records survive
   two launches, new edits persist and no private tabs return.
4. On the same distribution ZIP, record the keyboard and VoiceOver
   walkthrough (#84), privacy checks (#85) and switching guide (#86).
   Record Developer ID, notarization, stapling and Gatekeeper results.
   Keep unsupported or unperformed steps pending.

## Release decision

- For V2, require passing installation and upgrade records for both
  macOS 15 and the current supported release, all for the same ZIP.
- Reconcile every other issue in the target milestone. Link closure evidence
  or the maintainer's explicit scope decision for each. Link green required
  checks on the exact commit. A branch name or an earlier run is insufficient.
- Keep the decision on hold for any missing evidence, mismatch, failed or
  blocked prepublication check. Require Developer ID, notarization, stapling
  and distribution assessment evidence for the exact tested distribution
  ZIP. Record the maintainer decision and date with the sanitized results
  in [#30 for V1](https://github.com/gordysc/vein/issues/30) or
  [#87 for V2](https://github.com/gordysc/vein/issues/87) once authorized.
- After approval, publish the matching version tag and GitHub release with
  changes, macOS 15+ arm64 support, install and upgrade instructions, known
  limitations, the tested ZIP and its SHA-256 file. Preserve the tested bytes.
- From a clean desktop download both published assets again. Verify against
  the sidecar **and the original recorded digest**, install, repeat the
  identity check, launch normally and verify the bundled start page. Record the
  release URL and outcome. Stop and alert the maintainer on any discrepancy.
