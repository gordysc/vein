# Recover regular windows

Choose **File → New Window** (Command-N) to open another regular window.
To reopen your windows after a normal quit, turn on **Reopen previous tabs
at startup** in Settings. Leave the windows open and choose **Vein → Quit
Vein**. Closing a window removes it from recovery, even if it's your last
window. With the setting off, a normal quit clears the saved session.

After an unexpected exit, choose **Restore Tabs** to reopen the saved
windows or **Start Fresh** to discard them. Vein asks even if you turned
on automatic reopening. Clearing **Browsing history** in **Clear Browsing
Data** also clears recovery for all windows and the recently closed tabs.

## Which tabs return

Vein reloads eligible regular web addresses. It skips private windows,
start pages and form submissions that would need to be sent again.
Save your edits before quitting. Vein doesn't save form contents.

Only the selected page in each window loads at first. The other tabs
show the saved site and **Not loaded**. Point to a tab to see its full
address or use **Window → Search Tabs…** to find it. The address comes
from the saved session. Vein hasn't connected to that page yet.

Selecting a tab loads it. Dragging a tab or moving it to another
window selects it. To keep a tab unloaded, Control-click it and choose
**Move Tab Left** or **Move Tab Right**, or close it while it's in the
background.

Clearing recovery keeps open tabs available in this session. Only new
navigations, including selecting an unloaded tab, can save them again.

Pins return with their tabs, in the same order and window. A pin doesn't
reserve a place in recovery. Closing a pinned tab removes it from the
layout. Reopening it from History opens an ordinary tab. Private pins
last only for the current window.

The session holds up to **128 addresses across all windows**. Vein skips
windows with no eligible tabs and considers the rest in order of most
recent use.

1. Reserve one place for the selected tab of each of the first 128
   windows. Use the first eligible tab when the selection is ineligible.
2. Give each window as many of the remaining places as it can use before
   moving to the next window.
3. Keep a consecutive run of eligible tabs in strip order. Start at the
   left edge and shift right just far enough to include the selection.

For example, if the front window has 130 eligible tabs and two other
windows have one each, the front window keeps 126. If tab 129 is selected,
tabs 4 through 129 return, along with the other two windows.

Windows reopen on the current display with the most recently used regular
window in front. Vein doesn't store screen coordinates or display IDs.
If you launch Vein with a web link, that link stays selected in its own
tab in the front window.
