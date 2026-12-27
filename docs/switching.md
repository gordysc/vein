# Switch to Vein V2

**V2 is in development.** Use this guide once a signed, notarized V2
release is available. For V1, keep using the [V1 quick start](quick-start.md)
and [V1 tab recovery instructions](quick-start.md#recover-tabs).

- **Already using Vein?** [Back up V1 before opening V2](#upgrade-from-v1).
- **Coming from another browser?** [Install Vein](#install-vein-v2), then
  [bring your bookmarks](#bring-your-bookmarks). You can try Vein without
  changing your default browser.

## Upgrade from V1

**Keep a separate copy of your V1 profile.** V2 upgrades it on first use.
V1 cannot read the upgraded file. The recovery file changes as you browse.

1. Finish downloads and save your work. To reopen eligible pages, select
   **Reopen previous tabs at startup** in **Vein → Settings…**. With
   the pages still open, quit all copies of Vein using **Command-Q**.
2. [Back up the entire V1 profile](quick-start.md#keep-a-way-back-to-v1).
   Check the copy contains `profile.plist`. Keep the backup untouched
   and save the verified V1 ZIP or a separate copy of the entire V1 app.
3. [Install V2](#install-vein-v2) in the same Mac account. Leave the
   original profile and WebKit data in place. Open V2 and check your
   bookmarks in **Top Level**, history, search choice (including **Search
   Off**), startup setting and saved site permissions. A saved V1 session
   reopens as one regular window. Vein keeps the same WebKit store, so
   you may still be signed in.
4. Add a bookmark, quit and reopen V2. Check that the new bookmark and
   old records are still there. If anything is missing, stop and
   [check the profile](#if-the-upgrade-fails) before importing more data.

## Install Vein V2

You need an Apple silicon Mac running macOS 15 or later. Check **Apple
menu → About This Mac**. The installed app uses the Mac's WebKit and
needs no developer tools. If you have used V1 on this account,
[make the backup first](#upgrade-from-v1).

1. Get the macOS arm64 ZIP and its matching `.zip.sha256` file from the
   same [Vein release](https://github.com/gordysc/vein/releases). Skip
   source archives and local test builds. Keep the original ZIP intact.
2. In Finder, Control-click the folder containing both files and choose
   **Services → New Terminal at Folder**. Substitute the downloaded
   version for `2.0.0` in this example.

   ```sh
   shasum -a 256 -c Vein-2.0.0-macos-arm64.zip.sha256
   ```

   Stop unless the matching ZIP reports `OK`. If the ZIP expanded
   automatically, restore the original ZIP or download both files again
   with automatic opening turned off. Never make a new ZIP from the app.
   A matching checksum confirms the ZIP matches the supplied digest.
   It cannot establish who signed the app.
3. Expand the verified ZIP in Finder. Drag the entire **Vein.app** to
   **Applications**, replacing the old app if upgrading. To check the
   installed signature's integrity, run the following in Terminal.

   ```sh
   codesign --verify --deep --strict /Applications/Vein.app
   codesign --display --verbose=2 /Applications/Vein.app
   ```

   Stop if verification reports an error. Check the **Developer ID
   Application** authority against the publisher in the release information.
   If you cannot confirm the publisher, stop. Open Vein from Applications
   with normal macOS security settings. If macOS blocks it, leave
   protections on and report the problem. Compare **Vein → About Vein**
   with the release version.
4. To try a page, press **Command-L**, enter a web address and press
   **Return**. See [Open a page](quick-start.md#open-a-page) for the
   default browser setting.

## Bring your bookmarks

1. In your old browser, export bookmarks in Netscape bookmark HTML format
   (UTF-8). Keep the original collection until you have checked the move.
2. In a regular window choose **Bookmarks → Import Bookmarks…**. Open
   the file. Vein reads it locally, without visiting links, fetching icons
   or running scripts. Only bookmarks and folders transfer.
3. Check the destination and the accepted, duplicate and skipped counts.
   Counts include folders. **Cancel** leaves your collection unchanged.
   **Import** saves the additions together, starting at the top level.
   New items go at the end of their folders.
4. Open **Bookmarks → Show Bookmarks** (**Command-Option-B**). Search
   for a title or URL across all folders and check the **Folder** column.
   Choose **Open** or **Open in New Tab** to check a page you trust.

Vein names blank folders **Untitled Folder**. It matches folders by exact
name under the same parent, pairing repeated names in order. Within a
folder it keeps the first title for an address.
For example, `https://EXAMPLE.org:443` and `https://example.org/` count
as one. Scheme and host case, default ports and a missing root slash make
no difference. Queries and fragments count. The same address can appear
in different folders. Repeating an unchanged import skips duplicates.

Vein skips missing or invalid addresses, links outside HTTP and HTTPS,
and addresses with a username or password. It measures each URL and
title in UTF-8 bytes after decoding HTML entities. A URL over 64 KiB
counts as skipped. A bookmark title or folder name over 64 KiB stops
the entire import.

### Organize the collection

- In **Show Bookmarks**, choose **New Folder…**, give it a title and
  choose a parent under **Folder**. Choose **Save**. Use **Open** to
  enter a folder and the **Folder** menu to return to **Top Level**.
  The menu shortens long paths and numbers repeated names. Open **Edit…**
  to check the full title before changing a folder.
- **Command-Option-Up Arrow** and **Command-Option-Down Arrow** step
  through folders in menu order. Changing the current folder clears
  the search. While editing, the same keys change the destination.
- Select a bookmark or folder and choose **Edit…** (**Command-I**).
  Change its title or destination folder and choose **Save**. You cannot
  move a folder inside itself or one of its children.
- Use **Command-D** to save the current page in a folder. A filled star
  opens **Edit Bookmark…** for the first saved copy in collection order.
  Use **Show Bookmarks** to edit a different copy.
- **Remove** deletes a single bookmark immediately. For a folder, review
  the count including the folder and everything inside. Choose **Cancel**
  to keep them or **Remove Folder** to delete them.

You can save unrelated edits in different windows. If another window
changes the item or its destination, choose **Cancel** and reopen the
editor to review the changes. If Vein reports **Bookmarks changed**
during folder removal, cancel and check the updated contents and count
before trying again.

### Export a copy

**Treat the HTML file as private.** Folder names and titles can reveal
what you read. Full addresses can contain search terms, account details
or links that grant access to documents, even in the part after `?` or
`#`. Review what you have saved before sharing a copy.

Choose **Bookmarks → Export Bookmarks…**. Choose a private destination
for **Bookmarks.html** and select **Save**. Use a new name to keep an
older copy. Confirm replacement only if you want to overwrite it.
**Cancel** leaves the destination alone.

The UTF-8 HTML file contains the whole bookmark collection in folder
order. It excludes history, cookies, permissions and session recovery.
**Keep your original bookmarks and profile backup.** A successful export
can exceed Vein's [import limits](#if-the-upgrade-fails), including the
16 MiB file limit. Try importing the copy in a separate Mac account
with an empty Vein profile before relying on it. Leave your usual
profile in place.

## Work with windows and tabs

| To | Use |
| --- | --- |
| Open a regular window | **File → New Window** (**Command-N**) |
| Open a private window | **File → New Private Window** (**Command-Shift-N**) |
| Open a tab in this window | **File → New Tab** (**Command-T**) |
| Move the selected tab to a new regular window | **Window → Move Tab to New Window** (**Command-Option-N**) |
| Move it to an existing regular window | **Window → Move Tab to Window**, then choose the destination |
| Pin or unpin the selected tab | **Window → Pin Tab** or **Unpin Tab** (**Command-Shift-P**) |
| Find an open tab | **Window → Search Tabs…** (**Command-Shift-A**) |

Moving a live tab keeps its page, form edits and Back history. You can
also Control-click a background tab to move it. Moving the last tab leaves
a start page behind. **Downloads stay in the original window.** Keep
that window open until they [finish](#finish-downloads).

Moves are limited to regular windows. If the command is dimmed, check
both windows for open dialogs, active camera or microphone use and
full-screen video. If you allowed camera or microphone access but the
device never started, use **Stop camera** or **Stop microphone** in
the toolbar to cancel the pending request. You can then move the tab
without leaving the page.

Pins stay together at the left. When you unpin a tab, Vein puts it first
among the ordinary tabs. To close a pin, use **File → Close Pinned Tab**
(**Command-W**). Moving a pin to another window keeps it pinned. Reopening
a closed pin from History opens an ordinary tab. Bookmark pages you want
to keep independently of recovery.

In **Search Tabs…**, type a title or address. An empty query lists
regular windows by recent use and tabs in strip order. In a private
window, only that window's tabs appear. Check the window, tab number and
address for similar titles. Use **Up Arrow** or **Down Arrow** and
**Return** to switch, or **Escape** to go back. Vein searches locally
and discards the query when you dismiss the list.

### Reorder tabs

Drag a tab within its group of pinned or ordinary tabs. To scroll the
strip, hold the tab at either edge. Release the tab at the new position.
To cancel, press **Escape** before you release the tab.

To move a tab one place, Control-click the tab. Choose **Move Tab Left**
or **Move Tab Right**.

### Get local address matches

In a regular window, select **Vein → Settings… → Show local address
matches**. This starts off and works even with **Search Off**. It stays
off in private windows. Type or paste part of a title or address. Vein
lists up to five distinct destinations, bookmarks in collection order
first, then the newest matching visits. Long titles and addresses may
appear shortened. Opening a match uses its full address.

Click a match or highlight it with **Down Arrow** or **Up Arrow** and
press **Return**. **Escape** keeps your draft. Without a highlighted
match, **Return** uses the usual [address and search rules](quick-start.md#search-the-web).
Vein uses existing local records without sending keystrokes to a site
or keeping a second history. **Restore Defaults** turns matches off,
selects Google and sets startup to a fresh page.

### Recover pages

**History → Reopen Closed Tab** (**Command-Shift-T**) works back through
up to 20 eligible closed tabs in this window. To restore whole windows,
turn on **Reopen previous tabs at startup** in Settings and **quit with
Command-Q while the windows are open**. Closing a window removes it from
recovery, even the last one. A normal quit with the setting off starts
fresh next time.

After an unexpected exit, choose **Restore Tabs** to reopen the saved
layout. **Take care before pressing Return.** The default button,
**Start Fresh**, discards the layout. Vein saves recovery data while browsing even
with automatic reopening off. It can restore up to 128 eligible regular
addresses across all windows, including eligible pins. See
[which tabs return](recovery.md#which-tabs-return) if you have more.
Save your work first. Recovery skips private tabs, start pages and form
resubmissions.

Only the selected page in each window loads at first. **(Not loaded)**
in **Window → Tabs** or **Search Tabs…** marks a saved address. Hover
over the tab or use VoiceOver on its button for the full address. Vein
has yet to check the connection.

Selecting the tab, dragging it or moving it to another window loads
the page. This can send a saved search query again. To reorder a tab
without loading it, Control-click the background tab and choose
**Move Tab Left** or **Move Tab Right**. You can also highlight a
search result and press **Escape** without loading the page.

### Finish downloads

**View → Show Downloads** (**Command-Option-L**) shows this window's
transfers. Closing or moving the source tab leaves the transfer running
in its original window. If you try to close that window or quit,
**Keep Downloading** leaves Vein open.
**Cancel Downloads and Close** stops unfinished transfers in that window.
**Cancel Downloads and Quit** stops them in every window. Completed
files stay where you saved them.

## What stays on the Mac

Regular windows share [the local profile and website data](quick-start.md#what-vein-stores).
The profile also holds folder structure, the local matches setting and
eligible window layouts. A web link from another app opens in the most
recently used regular window or a new regular window.

Look for **Private** in the toolbar. [Private windows](quick-start.md#private-windows)
share a temporary session until the last one closes. Private visits,
pins and tabs stay out of history and recovery. Bookmarks you save,
exports and downloads can remain after you close the window.

In a regular window, open **Vein → Settings… → Clear Browsing Data…**.
Leave **All sites** selected. Check **Browsing history**, choose
**Clear Selected…**, review the warning and confirm **Clear Data**.
This clears visits, recovery and recently closed tabs across windows.
It leaves open tabs in place, including unloaded ones. A subsequent
navigation can create a new record.
An address can still match a saved bookmark. Remove it separately in
**Show Bookmarks**. Delete unwanted exports and backup copies separately.
See [other clearing options and site resets](quick-start.md#clear-browsing-data)
before removing sign-ins, offline data or permissions.

## If the upgrade fails

- **Temporary profile or changes will not save.** Quit all copies. Check
  free space and folder permissions, then reopen the compatible app.
  Keep the original profile intact. A temporary profile cannot save your
  bookmarks or settings.
- **Incompatible or damaged profile.** Quit and preserve the whole
  folder before trying recovery. Use a compatible build for a version
  warning. For a damaged file, consult the
  [profile recovery steps](quick-start.md#recover-a-damaged-profile).
- **Need to return to V1?** [Restore your original backup](quick-start.md#keep-a-way-back-to-v1)
  before opening V1. Going back loses newer changes in the restored
  copy and can bring back removed visits and permissions. WebKit storage
  changes remain.
- **Import fails.** Use a complete UTF-8 export of at most 16 MiB and
  50,000 entries, including up to 4,096 folders nested at most 32 levels
  deep. Shorten titles or folder names over 64 KiB after HTML decoding.
  For a file or entry count over the limit, split the export into
  smaller files.
  If the collection changed after you opened the import preview, start
  the import again and review the new counts.
- **Export fails.** The number in **Unsupported addresses: N** tells
  you how many bookmarks need attention. In **Show Bookmarks**, use
  **Edit…** to correct them. Each bookmark needs an HTTP or HTTPS
  address without embedded credentials. Vein stops the export before
  replacing an existing file. For a write error, check free space or
  try another writable folder.

The [known limits](quick-start.md#known-limits) on Find, site access,
media and update checks still apply. For installation and reporting
help, see [Troubleshooting](quick-start.md#troubleshooting).
Keep private data out of reports. For keyboard access, see the
[V2 walkthrough](keyboard.md#v2-keyboard-and-voiceover).
