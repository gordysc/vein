# Keyboard and VoiceOver walkthrough

Use an isolated test desktop, a disposable profile and the loopback pages
in the tab test fixture. Run `make test` there to repeat the automated
checks. The menu test sends AppKit key events within Vein. It does not
send keystrokes to other apps.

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

The physical pointer walkthrough is pending at both 1× and 2× display
scales. On an isolated desktop, narrow the window and open seven tabs.
Hold a tab at each edge until the strip stops scrolling. Check that the
grabbed spot follows the pointer, then drop in the first, middle and last
positions. Repeat with Escape and check the order, focus and page state.
Try **Move Tab Left** and **Move Tab Right** from the tab menu as well.

Manual keyboard traversal, Command-W in a separate key panel, spoken
VoiceOver output including failure announcements, and system-wide text
scaling still need a desktop pass.
VoiceOver was off and no assistive settings were changed.
