# Privacy checks

For V2, start with the [additional candidate checks](#v2-candidate-checks).

## V1 privacy checks

**Release decision — hold.** No integrated release candidate has been tested.
Use [SECURITY.md](../SECURITY.md) for reporting, engine identification and
upgrade instructions. Keep findings and raw evidence private.

| Boundary | Required observation | Candidate result |
| --- | --- | --- |
| Certificate errors | Untrusted page blocked, previous site remains identifiable, no bypass | Pending |
| Native features | Page and frames cannot see the form or media bridges or invoke internal actions | Pending |
| Origin separation | Cross-origin document blocked, same-origin control readable, local storage separate | Pending |
| Permission revocation | Forget stops use, clears the decision across windows and requires consent again after restart | Pending |
| External apps | Unsupported requests blocked, recognized scheme prompts with origin, cancel launches nothing | Pending |
| Private session | Normal state stays isolated, private state disappears on close and restart | Pending |
| Cleared data | Selected records stay gone across restart and recovery, retained controls survive | Pending |
| Diagnostics | No private or cleared markers in output, logs, recovery files or crash reports | Pending |
| Distribution | Verified package, system WebKit and applicable Apple fixes confirmed | Pending |

For each row record pass or fail, date, commit, app version/build, artifact
SHA-256, macOS version/build, WebKit build and which tests ran. Distinguish
local automation from checks of the unmodified distribution build. Leave
missing evidence pending. A failure or pending check blocks sign-off. Fix
blockers privately, add a failing regression case, then repeat affected
checks and the full suite on the replacement build. Share only the sanitized
summary and upgrade action.

## Local automation

Use an isolated, offline macOS test VM on Apple silicon with Xcode's Python 3.
Run `make test` from the repository root inside the guest. To repeat the
focused checks after `make build`, run the following inside the same guest.

```sh
(
  set -e
  unset VEIN_TEST_HOME VEIN_TEST_START_PAGE VEIN_PRIVATE_RESTART
  for check in privacy trust permissions contexts private clear-data; do
    bash "tests/$check.sh" build/Vein.app/Contents/MacOS/Vein
  done
)
```

The privacy test checks the system WebKit link and scanner, then uses Vein's
delegates to verify frame access, form and media bridge visibility and
storage on two loopback ports. The private and clear-data tests search captured process
output and disposable homes for synthetic URL and storage markers. They also
check cache and temporary directories belonging to the test app and its
WebKit helpers. A failed clearing step can leave its initial records, so disk
checks for clearing require a successful step. The private test includes an
interrupted session. Forced termination exercises recovery without
guaranteeing a crash report.

### Superseded development results

**Use only results for the exact revision under review.** Since the run
below, the clearing logic and tests changed. The tests now also check
private Cache Storage, media bridge visibility and redaction of residual
category diagnostics.

On 2026-12-27 all six focused suites and 13 related Blood tests passed on an
interim local build of Vein 0.1.0 (1) on arm64 macOS 27.3 (26C62), system
WebKit 22626.1.17.11.6. That build combined the clearing and private window
branches (local revisions `20e1f23` and `3bcbdb3`).

| Check | Development build |
| --- | --- |
| Certificate errors | Pass. WebKit rejected the untrusted certificate and Vein preserved the previous site identity. |
| Native features and origins | Pass. The form bridge stayed hidden, internal navigation was blocked and local storage stayed separate across ports. |
| Permission revocation | Pass with simulated capture. Revocation stopped use and a new request required consent. |
| External apps | Pass with a fake workspace. Cancel prevented handoff and approval opened the requested URL once. |
| Private restart | Pass. Only the normal session was restored. The saved bookmark and downloaded file survived. |
| Clearing | Pass across four launches, including a restored signed-in window. The control bookmark survived. |
| Artifact scans | Pass. No private or cleared markers in captured output or scanned files. All nine scanner tests in that build passed. |

The post-clear query found no Screen Time records. Deletion of an existing
Screen Time record remains unverified. The unmodified package, macOS 15,
system logs, crash output and files outside the scanned locations also need
verification. Repeat on the final merged build before updating the candidate
results.

Review the integrated source alongside the tests. Check WebKit trust handling,
file read scope, navigation and popup policies, all script message handlers
and content worlds, data store selection for new tabs and popups, profile
writers, recovery snapshots, permission callbacks and logging. Check that
test hooks and signing secrets are absent from the distributed bundle.

## Candidate walkthrough

Use a disposable macOS account on an isolated test Mac, synthetic inputs and
loopback only. Keep default security settings. Follow the
[candidate procedure](release-candidate.md) to verify the checksum, signature
and installed updates before launch. Require notarization for distribution.
Keep local packages on hold. Use the extracted app without the test library.
Disable search and enter complete fixture URLs.
Never grant trust, open an external app, use real capture devices or collect
diagnostics from a personal account.

1. Run the trust fixture in another terminal and open the printed HTTP URL
   followed by the HTTPS URL. Verify the redirect updates the displayed
   origin. Expect the certificate error to block the HTTPS document. Check
   the warning, site identity and return action. Stop the fixture with Return.

   ```sh
   python3 -B tests/trust_sites.py /bin/bash -c 'echo "$VEIN_TRUST_HTTP $VEIN_TRUST_HTTPS"; read -r'
   ```

2. Start `python3 -B tests/privacy/sites.py`. Keep it running through all
   relaunches so the ports stay fixed. Open the printed URL. Expect
   **Separated** and **Empty**. Choose **Internal scheme** and verify no
   privileged action or navigation. With a mail handler already available,
   choose **External prompt**, verify the requesting origin and scheme,
   then cancel. Use the UI delegate tests with a fake workspace for approval,
   missing handlers and suppressed prompts.
3. Use the permission tests with synthetic capture decisions and isolated
   HTTPS origins. Check denial, grant, a second origin with no inherited
   grant, then forget the first site's permission while in use. Verify that
   active use stops and no stale prompt grants access. Relaunch and require
   a new prompt. Record any untested OS or device behavior separately.
4. Save a harmless control bookmark in a normal window. In a private window
   append `VeinPrivate27` to the printed URL. Click **Store marker**, verify
   **Stored** and reload to confirm it persists during the session. Check the
   root URL in a normal window still shows **Empty**. Close all private
   windows, open a fresh private window and check the root again. Quit and
   restart. Check history, suggestions, recently closed tabs and recovery
   for the private URL or title. Check both window types at the root again.
5. In a normal window append `VeinClear27` to the printed URL. Store the
   marker, reload and verify **Stored** and a history entry. Choose **Second
   origin** and expect **Cookie only**. Both ports share a host. Return to
   the first origin, close the marked tab, then clear history, site data and
   session recovery. Keep bookmarks. Quit, relaunch and check the root for
   **Empty**, the bookmark for retention and all history and recovery views
   for absence. Never revisit a marked URL during absence checks.
6. On macOS 26 or later, also repeat the history check with a disposable
   account already set up for Screen Time. Check for WebKit Screen Time
   records in Vein's store before clearing, immediately afterward and after
   restart. Require an actual pre-clear record to verify deletion. If none
   can be produced, leave this check pending. Keep system settings unchanged.
7. Repeat with interrupted sessions in a disposable test VM. Interrupt only
   the dedicated test instance while a private page is open or after clearing
   completes. Inspect the recovery offer and any restored tabs. Verify the
   same absence checks before discarding the account. Stop the fixture with
   Control-C.

## Inspect evidence locally

Capture stdout and stderr from each launch, including the first one. In the
disposable account collect only this run's Vein and associated WebKit log
entries and crash reports by time and process. Include app profile records,
backups, recovery files and saved window state after close, after clearing
and again after relaunch. Inspect the store through the fixture and browser
UI as well.

Check the roots returned by `getconf DARWIN_USER_CACHE_DIR` and
`getconf DARWIN_USER_TEMP_DIR`. A temporary home alone does not isolate these
locations. Limit inspection to the candidate's bundle ID directory and its
WebKit helper directories, such as `com.apple.WebKit.Networking+<bundle-id>`,
`com.apple.WebKit.WebContent+<bundle-id>` and `com.apple.WebKit.GPU+<bundle-id>`.
Verify the names on the tested OS, including any WebContent variants in use.
Never scan the entire roots. Keep each set of files in its own private
temporary directory.
Run the scanner on each set, for example with `evidence` set to that directory.

```sh
python3 -B tests/privacy/check_artifacts.py \
  --marker VeinPrivate27 --marker VeinClear27 "${evidence:?}"
```

The scanner fails on a match in a name or file, a missing input, a link,
a special file or an empty input directory. It checks uncompressed ASCII
markers in UTF-8 and UTF-16 in either byte order. Inspect decoded or compressed
reports separately. A clean scan alone cannot prove deletion. Verify coverage
of each source. Without a representative crash report, leave crash output
pending. Never upload raw artifacts. Discard the disposable environment
after recording the results.

## V2 candidate checks

**Hold.** Use this section only with the integrated V2 features. Repeat the
[candidate walkthrough](#candidate-walkthrough) and
[evidence inspection](#inspect-evidence-locally) on the same verified
distribution ZIP as the [upgrade checks](release-candidate.md). Copy the
V1 table into a fresh private record for each V2 environment. Record each
boundary separately, including any unverified OS behavior.

Use the build fields above plus the Git tree, clean installation or V1
upgrade, and clean or interrupted exit. Record only the outcome, test
method and any missing coverage per row. A failure, missing result or
changed artifact keeps the candidate on hold. Keep raw evidence and
security findings private under [SECURITY.md](../SECURITY.md).

| Additional V2 boundary | Required observation | Candidate result |
| --- | --- | --- |
| Tab search | Current regular tabs across windows, private results confined to their own window, no retained queries | Pending |
| Local address matches | Opt-in only, no private matches, stale results unusable after deletion | Pending |
| Recovery copy | No deleted history or session in either profile copy or after recovery | Pending |
| Private pins and transfers | No private layout or transfer records after either exit, deliberate saves survive | Pending |
| Local operations | Preview, matching, search and export make no requests, background restore waits for selection | Pending |
| Export | Only the expected bookmark and portable HTML structure | Pending |
| Diagnostics | No browsing or query markers in process output, system logs or crash reports | Pending |

### Local regression coverage

Follow [the local test procedure](ci.md) on the integrated tree. The V2
`privacy`, `private` and `clear-data` suites run with the focused commands
above. The private test substitutes file pickers, checks the entire export
and leaves a private pin and a completed download open at each exit.
It checks both profile copies for the same saved bookmark and the expected
regular window, first without a pin and then with one.
The clearing test holds a result from a second window, checks both profile
copies and relaunches from the post-clear recovery copy. Include the
[combined journeys](journeys.md) and feature suites for bookmark HTML,
tab search, address matches, pins and deferred loading. Record development
results separately from candidate observations.

### Set up the V2 fixture

Use a disposable, offline test environment with loopback only. Keep the
unmodified app and the fixture running in the same guest. Use an empty
bookmark collection for this one-bookmark export comparison. For an
upgrade run prepare that state in a separate disposable V1 account before
upgrading. Leave the migration evidence and its original controls intact.

```sh
mkdir -m 700 "$HOME/VeinFixture" && python3 -B tests/privacy/switching.py "$HOME/VeinFixture"
```

Keep the server running across relaunches. In the system file panels use
`~/VeinFixture` in the disposable account. Keep its full path private.
Append each name below to the printed loopback root, including its trailing
slash. Choose **Search Off**, enable session restore and start with local
address matches off. Capture diagnostics from the first launch.

| Name | Use |
| --- | --- |
| `VeinRegular85` | Selected regular page |
| `VeinDeferred85` | Unselected regular page |
| `VeinClear85` | Visit to delete, never bookmarked |
| `VeinPrivate85` | Private pin and download source, never bookmarked |
| `VeinExport85` | Deliberately saved bookmark, title and destination |
| `VeinQuery85` | Unsubmitted text only |

Press Return in the fixture terminal before and after each operation for
cumulative counts. Verify the relevant count increases on an explicit load.
Require no increase during local operations and zero **other** requests.
The counters see only HTTP at this listener. Check attempted connections,
DNS and prefetch separately with available guest network diagnostics
scoped to Vein and its WebKit helpers. Keep the guest offline. Leave
unobserved traffic pending even when the counters are unchanged.

### Exercise both exit paths

1. Preview `preview.html` from the fixture directory through **Bookmarks →
   Import Bookmarks…**. Expect one accepted entry. Cancel and verify the
   collection stays empty. Neither preview nor cancellation should fetch
   the link, script, image or icon.
2. Visit the deferred page, then open the regular page in a new foreground
   tab. In another regular window keep a start tab and visit the page to
   clear in a second tab. Switch windows and use **Window → Search Tabs…**
   to find it by title and address.
   Check that typing in the address field gives no matches until you enable
   **Show local address matches**. Type, paste, highlight and dismiss the
   history match without submitting. Try the unsent query in both fields.
3. In a private window visit the export page and bookmark it without
   changing the title. Navigate to the private page, choose **Pin Tab**,
   open another private tab and return to the pin. Choose **Save file**.
   Save the response in the fixture directory. Check that only this
   window lists the download. Search from another private window and a
   regular window. Neither may find the private pin. The first private
   window must find its pin and exclude regular tabs. Address matching
   stays off in private windows.
4. From a regular window choose **Bookmarks → Export Bookmarks…**. Save
   as `export.html` in the fixture directory. Enter `verify` in the fixture
   terminal. Require an exact match, including no history, cookie,
   permission, profile or recovery metadata. Inspect as data only.
   A failed check keeps the fixture running on the same port and makes
   it exit with a failure status at the end of the run.
5. Quit with Command-Q while the private windows are open. Inspect disk
   and diagnostics before relaunch. On restart only the selected regular
   pages should load. Find the deferred tab without activating it. Verify
   its count stays fixed until selection, then increases by one. Verify
   that regular history and matches remain. Check that no private window
   returns and that pins, history, matches, recent tabs and download lists
   contain no private activity. Check the bookmark, export and file containing `saved file`
   remain. Repeat with the regular page selected, the deferred tab in the
   background and fresh private activity. Keep the single bookmark from
   step 3 without bookmarking the page again. Save a second download under a
   different name. Interrupt only the test instance.
   Expect no restored request before **Restore Tabs**. Repeat all checks.
6. Open a start tab in the second window before closing the marked page
   so the window stays open. Leave the page unbookmarked. Verify tab search loses
   the closed page while its history match remains. Highlight that match
   and clear **Browsing history** for **All sites** from another window.
   Require successful deletion including recent tabs and session recovery.
   Check the stale result cannot navigate. Switch windows and repeat both
   searches. The deleted page must stay absent and the saved bookmark
   must still match. A live tab can still appear in tab search.
7. Inspect both profile files immediately and after exit. With the app
   stopped, preserve the post-clear recovery copy privately. Relaunch
   normally, then repeat the check on a disposable copy using that exact
   `recovery.plist` in place of `profile.plist`. Repeat after interrupting
   immediately after a successful clear. Require no old snapshot, pin,
   closed tab, match or request for the deleted page. Recheck the retained
   controls. Never use a backup from before deletion to prove this result.
   Keep each repetition's evidence separate and seed the marked visit
   again only when starting a new run.

### Inspect V2 evidence

Follow the scope and scanner limits above. Check for the private and
unsent markers after every exit. Add the cleared marker only after a
successful clear. For example, scan a private copy of post-clear app data
with the following command.

```sh
python3 -B tests/privacy/check_artifacts.py --marker VeinPrivate85 \
  --marker VeinQuery85 --marker VeinClear85 "${evidence:?}"
```

For diagnostics scan for **all six** markers from the first launch,
including regular, deferred and exported data. Inspect decoded records
for unexpected fields. The scanner skips extended attributes and system
quarantine records. In the disposable guest inspect each saved download
with `xattr -l "$file"`, setting `file` to its path. Check decoded origin
metadata and only the quarantine event for that file and run for private
markers. Keep the output private. If either source cannot be checked,
leave download metadata pending. Check the deliberate
bookmark and files separately from transient records. Do not mix the
fixture inputs or older evidence into an absence scan. Enter `stop` in the
fixture terminal and discard the guest after recording sanitized results.
