# Keyboard and VoiceOver walkthrough

Use an isolated test desktop, a disposable profile and the loopback pages
in the tab test fixture. Run `make test` there to repeat the automated
checks. The menu test sends AppKit key events within Vein. It does not
send keystrokes to other apps.

The first walkthrough applies to V1. For the additional commands in
development, see [V2 keyboard and VoiceOver](#v2-keyboard-and-voiceover).

| Action | Keys |
| --- | --- |
| Open Settings | Command-comma |
| Select the address | Command-L |
| Move between the address and the page | F6 (Fn-F6 on some keyboards) |
| Open or close a tab | Command-T or Command-W |
| New Private Window | Command-Shift-N |
| Reopen the most recently closed eligible tab | Command-Shift-T |
| Move to the next or previous tab | Control-Tab or Control-Shift-Tab |
| Select one of the first eight tabs | Command-1 through Command-8 |
| Select the last tab | Command-9 |
| Back or Forward | Command-[ or Command-] |
| Show All History | Command-Y |
| Bookmark this page or edit its bookmark | Command-D |
| Show Bookmarks | Command-Option-B |
| Reload or stop a load | Command-R or Command-period |
| Find on the page | Command-F |
| Next or previous match | Command-G or Command-Shift-G |
| Close Find and focus the page | Escape |
| Zoom in or out in this tab | Command-plus or Command-minus |
| Reset this tab to 100% | Command-0 |
| Show Downloads | Command-Option-L |
| Close the window | Command-Shift-W |

Find searches visible text in the main HTML document. It ignores case
and treats straight and curly quotes as distinct. It skips embedded
frames, shadow trees, form values and PDFs. The page can inspect the
highlighted range through its CSS highlight registry. If the page loads
more text after a search or URL change, use Next or Previous to update the
count. Zoom uses 10-point steps from 50% to 200%.

## Keyboard only

1. Select the address, enter the local first page and press Return. Use F6
   twice and check that focus moves to the address and back. With keyboard
   navigation enabled, use Tab and Shift-Tab through the visible controls.
   Check that the focus ring follows the focused control.
2. In a page input, enter text, move the caret, press Delete and use Undo.
   The text should change and the browser should stay on the page.
3. Follow a link, go back, go forward and reload. Stop a slow load. Check
   that Stop changes back to Reload.
4. Open enough tabs to overflow the strip. Cycle in both directions and use
   the number keys. Use Control-F2 (or Fn-Control-F2) to reach the menu bar.
   In Window → Tabs, check the selected item and choose a tab outside the
   visible strip. Close it and check which page receives focus.
5. Use Find to search for repeated text. Check that the count wraps in both
   directions and Escape clears the highlight and focuses the page. Change
   the zoom, switch tabs and verify that only the first tab changed.
6. Open a transient panel and press Escape. Check that the panel dismisses
   and focus returns to its opener. If the opener has gone away, check that
   the active page receives focus.
7. Use the **New Private Window** shortcut. Look for **Private** in the
   toolbar. Close the private window. Make sure the regular window stays open.

## VoiceOver and larger text

On a test desktop with VoiceOver already running, repeat the walkthrough.
Use the VoiceOver cursor to inspect the address and its value, the tab names
and selected state, and the available and dimmed navigation controls. Check
that the active page's loading failure is announced and that its recovery
actions have names. Repeat at larger system text sizes in a narrow window.
Check that the address, navigation and tab commands remain reachable.

## Verification record

On macOS 27.3 arm64, the automated walkthrough exercised tab shortcuts,
editing inside a WebKit input, the address focus ring setting, a test panel
with an Escape button, draft and selection restoration, overflow and
window routing. It also checked that an attached sheet blocks tab commands
without losing tab names or selection. A minimized window retained its menu
when the other window closed and ignored Command-W and Command-T.
It queried AppKit accessibility properties and checked a 26-point address
field at minimum window width. The test used local pages and disposable data.

A separate disposable build with #8 verified the error group's accessible
name and role, and that F6 reached a visible recovery button and returned
to the address field. All nine recovery steps passed.

The tab test uses synthetic events to drag past both edges, drop in a
scrolled strip and cancel with Escape while another tab closes. The
editing test uses a disposable pasteboard. A check of **Copy Link** on
the macOS clipboard is still pending.

The automated pointer test passed on V2 revision `2fb217b` at 1× and 2×.
The test used system pointer events in isolated macOS 15.7.7 arm64 guests.
Each window was 560 points wide with seven tabs. The strip scrolled at
both edges. The drops landed in slots 1, 4 and 7. The horizontal error
at the grab point was zero in all 186 samples where the tab was
free to move.

Escape restored the order, selection, scroll position, address focus and
draft. The page kept its form value. The test called both menu actions
directly.

A physical mouse check and a visual check are still pending. To repeat
the test, use an isolated desktop. Make the window narrow. Open seven tabs.
Hold a tab at each edge until the strip stops scrolling. Check that the
grabbed spot follows the pointer, then drop in the first, middle and last
positions. Repeat with Escape and check the order, focus and page state.
Try **Move Tab Left** and **Move Tab Right** from the tab menu as well.

Manual keyboard traversal, Command-W in a separate key panel, spoken
VoiceOver output including failure announcements, and system-wide text
scaling still need a desktop pass.
VoiceOver was off and no assistive settings were changed.

## V2 keyboard and VoiceOver

Use the [V2 switching guide](switching.md) alongside the V1 walkthrough.
These commands require the corresponding V2 features.

| Action | Keys |
| --- | --- |
| File → New Window (regular) | Command-N |
| Move the selected regular tab to a new window | Command-Option-N |
| Search open tabs | Command-Shift-A |
| Pin or unpin the selected tab | Command-Shift-P |
| Close the selected tab, including a pin | Command-W |
| Edit a selected bookmark or folder in Show Bookmarks | Command-I |
| Change the current folder in Show Bookmarks or the destination while editing | Command-Option-Up Arrow or Command-Option-Down Arrow |
| Save or cancel the edit | Return or Escape |
| Highlight a local address match or a tab search result | Up Arrow or Down Arrow |
| Choose the highlighted item or dismiss the list | Return or Escape |

### Prepare the walkthrough

Use the [identified installed candidate](release-candidate.md#identify-the-installed-copy)
on a disposable, isolated local desktop with only loopback access. Use
synthetic bookmarks, an editable page and a slow download. Give two
regular windows and two private windows distinct test addresses. Include
two pages with the same title. Choose **Search Off**. Use a desktop
with keyboard navigation available and repeat with VoiceOver running.

For the browsing checks on a guest with Python 3, use the sign-in form
from the [journey pages](journeys.md#desktop-checklist) for unsaved
edits. In another terminal in the guest, start this fixture from the
same revision. Keep both servers running across restarts.

```sh
python3 -B tests/transfers.py /bin/bash -c 'echo "$VEIN_TRANSFER_URL"; echo "$VEIN_PRIVATE_URL"; read -r'
```

Use the first address in regular windows and the second in private
windows. Both show **Files**. Add a different fragment such as `#one`
or `#two` to each address to distinguish tabs. Choose **Save** to start
a transfer that stalls for 30 seconds. Retry if it times out. Press
Return in the fixture terminal to stop the servers when finished.

Use Control-F2 (or Fn-Control-F2) and arrows to reach commands without
shortcuts. Use Tab and Shift-Tab in both directions, Space to press the
focused button and Escape to back out of menus. For each dialog, try
the safe exit first, then repeat and complete the action. Check the
default before pressing Return. Some prompts discard data.

At each step check the focus ring, spoken name, role, value, selection
and availability. Shortcuts must leave the tab behind a sheet intact.
Command-N can still open a separate regular window.
Start with a partial selection in an address draft. On cancellation,
check the original field, text and selection or the originating list
and row. If the opener closed, use F6 and Command-L to check that a
surviving page and its address field are usable.

### Bookmarks

Save the following as a UTF-8 HTML file in the guest. Replace `ORIGIN`
with the first download fixture address including its trailing slash. On an
empty collection expect two additions (one folder and one bookmark),
one duplicate and one skipped link.

```html
<!DOCTYPE NETSCAPE-Bookmark-file-1>
<DL><p>
  <DT><H3>Test folder</H3>
  <DL><p>
    <DT><A HREF="ORIGIN">First title</A>
    <DT><A HREF="ORIGIN">Second title</A>
    <DT><A HREF="about:blank">Unsupported</A>
  </DL><p>
</DL><p>
```

1. Choose **Bookmarks → Import Bookmarks…**. Cancel the file chooser.
   Reopen it with a nested HTML collection containing a duplicate and
   an unsupported link. Check the spoken destination and all three
   counts. Cancel the preview, verify no additions, then import. Repeat
   the import and dismiss the no-new-items message.
2. Press Command-Option-B. Check **Search bookmarks**, **Current folder**
   and the **Bookmarks** table. With **New Folder…**, cancel and then
   create a folder. Search across folders. Check the selected row's
   title, URL or folder type and containing path. Use Command-Option-Up
   Arrow and Command-Option-Down Arrow to change folders in menu order.
   Check that the search clears and listen for the new folder name.
   Select a bookmark and press Command-I. Use the same keys to change
   its destination. Check the spoken destination, cancel and repeat with
   **Save**. Move a folder the same way. Try Command-D on a page too.
3. Choose **Remove** on a folder containing test items. Check the
   warning includes the folder and its contents. Cancel and verify
   the same selection. Repeat with **Remove Folder** on disposable data.
   Check that focus cannot remove a different row by mistake. Use
   **Done** to return to the browser.
4. Choose **Bookmarks → Export Bookmarks…**. Check the warning about
   personal information. Cancel the save panel, then save a copy.
   Try the same filename, cancel replacement and verify the original
   file remains. Repeat and confirm replacement of the test copy.

### Windows, tabs and addresses

1. Open regular and private windows with Command-N and Command-Shift-N.
   Verify the window titles and **Private browsing information** button.
   Dismiss its explanation. Use the **Window** menu to switch. Check
   that Command-L and Control-Tab affect only the active window.
2. In a regular tab, enter an unsaved form value. Open **Window → Move
   Tab to Window**, cancel, then choose the other regular window. Check
   the destination excludes private windows. Verify page focus and the
   edit. Move again with Command-Option-N. Moving the last tab should
   leave a usable start page behind.
3. Pin two tabs. Check their title, site, pinned and selected states,
   mute control when present and order in **Window → Tabs**. Overflow
   the strip and reach both pins with the keyboard. Move a pin across
   regular windows. Unpin it and verify the page survives. Try
   **Close Pinned Tab** on an edited pin, cancel the leave prompt,
   then close the test tab and verify the next selection.
4. Press Command-Shift-A. Check **Search tabs** and the **Open tabs**
   table. Filter by title and by address. Arrow through matches and
   listen for position, source window, tab number, title and address.
   Check no-match feedback. Escape must restore the draft selection.
   Repeat with Return to focus the chosen page. Each private search
   must include only its own window. Check results and announcements
   for leaks in both directions, including after switching windows.
5. In regular Settings enable **Show local address matches**. With
   Command-L type part of a saved title. Arrow through bookmark and
   history matches. Listen for source, title and address. Escape must
   leave the draft and focus in the field. Repeat with Return to open a
   highlighted match. Check that unselected text still obeys Search Off.
   Switch to a private window while a regular match is highlighted.
   Check for stray announcements and confirm the private field has no
   matches. Turn the setting off and check the regular list disappears.

### Downloads, recovery and clearing

1. Start slow downloads in regular and private windows. Cancel a save
   panel and retry. Move the regular source tab with Command-Option-N,
   then close that tab. Use Command-Option-L in both regular windows.
   Check that only the original window reports the transfer. In that
   window, try Command-Shift-W and Command-Q separately. Cancel an
   unsaved-edit prompt first. On retry, continue to the download warning.
   Check the spoken scope, safe default and absence of private filenames,
   sites and paths in the regular window. **Keep Downloading** must keep
   windows, edits and transfers intact. Repeat with **Cancel Downloads
   and Close** for one window and **Cancel Downloads and Quit** for all.
   Verify focus in the surviving window after a close.
2. Reopen Vein. Prepare two regular windows with several tabs, including
   a background pin, and a private window. Enable **Reopen previous tabs
   at startup**. Quit with Command-Q and
   relaunch. Check the front regular window, selected pages, pin order
   and absence of private tabs. Without activating a background pin,
   check **Window → Tabs** for its number, **Pinned**, host and
   **(Not loaded)**. The tab button should announce **Pinned**, **Not
   loaded** and the full saved address. Open **Search Tabs…** and
   highlight the same result. Check that **Not loaded** appears and
   is announced. Press Escape and verify the tab stays unloaded. Repeat
   with Return and check that loading feedback replaces the deferred
   state, followed by the title and site.
3. Repeat the [interruption check](release-candidate.md#exercise-the-integrated-package)
   with disposable state. Check that **Start Fresh** is the default
   before pressing Return. Listen for the consequence of that choice.
   Choose **Restore Tabs** and verify focus. Repeat the interruption and
   choose **Start Fresh** to discard the layout. These are separate
   decisions. Neither button pauses recovery for later.
4. With new test visits and pins, open **Clear Browsing Data…** in
   Settings. Cancel the chooser. Repeat with **Browsing history** for
   all sites. Cancel the confirmation and check the records remain.
   Then clear the data. Without navigating again, quit and confirm that
   cleared tabs and pins do not return.

### Long hostnames in restored tabs

Use a separate disposable guest account with Vein closed and no existing
profile. Start the transfer fixture in this guest. In a second terminal
replace `ORIGIN` with its first URL. Create a synthetic session like the
[deferred restore fixture](../tests/deferred.py). If the profile folder
already exists, stop and use a fresh account.

```sh
python3 -B - 'ORIGIN' <<'PY'
from pathlib import Path
import plistlib, sys, uuid

origin = sys.argv[1]
if not origin.startswith("http://127.0.0.1:"):
    raise SystemExit("Use the local transfer fixture URL")
host = "http://a-very-long-hostname-that-will-not-fit-in-a-tab.localhost/"
window = {"selected": 2, "pinned": [0], "tabs": [host + "pin", host + "tab", origin]}
snapshot = {"version": 2, "clean": True, "windows": [window]}
records = {"session.restoreOnStartup": True, "session.snapshot": snapshot}
folder = Path.home() / "Library/Application Support/Vein"
folder.mkdir()
with (folder / "profile.plist").open("xb") as output:
    plistlib.dump({"version": 2, "store": str(uuid.uuid4()), "records": records}, output)
PY
```

Launch Vein. Only the third page should load. Leave both long names
in the background throughout this check so neither needs to resolve.
With the VoiceOver cursor, inspect both buttons without activating them.
Check for **Pinned** on the first only and **Not loaded** before each
full address. At minimum window width, check that **(Not loaded)** stays
visible before both shortened hostnames and that each tooltip gives the
full address. Discard the test account afterward.

### V2 verification record

**Pending. No V2 candidate has been checked here.** Keep a separate
private record for each ZIP, desktop and run. Include the date, version,
commit, tree, ZIP digest, macOS and WebKit builds, keyboard layout,
window width, text size and display scale. Repeat at normal and larger
text sizes, at minimum and normal window width, at 1× and 2×. Record
clipping, hidden focus, shortcut collisions and any spoken data from
the wrong context. Keep the actual text and addresses private.

| Check on the same candidate | Status |
| --- | --- |
| Physical keyboard completion, cancellation and focus in every workflow | Pending |
| Spoken VoiceOver feedback, selected rows, states and privacy boundaries | Pending |
| Larger text, narrow windows and both display scales | Pending |
| Clean install and V1 upgrade walkthroughs on macOS 15 and the current supported release | Pending |
| Guide links, command names, shortcuts and limitations against installed V2 | Pending |

For each guide run, use a separate clean account or a disposable upgrade
from the published V1 package. Follow the [switching guide](switching.md)
through a second launch. Compare the saved records, folder order and
destinations. Check the export in a fresh profile. Use the verified ZIP
and local fixtures in place of public downloads and sites. Keep any
skipped steps pending. Record automated AppKit checks separately from
physical input, spoken output and display checks.
