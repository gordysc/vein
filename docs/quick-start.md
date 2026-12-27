# Vein V1 quick start

**V1 is in development.** There is no public V1 download yet. This guide
describes the planned release. Features and menu names may change as work
continues. To try the current code, see [Build and run](../README.md#build-and-run).

## Install Vein

You need an Apple silicon Mac (arm64) running macOS 15 or later. Check the
chip and macOS version in **Apple menu → About This Mac**. The packaged app
uses the Mac's own WebKit and needs no developer tools or Blood installation.

1. Once V1 ships, open [Vein releases](https://github.com/gordysc/vein/releases).
   Download the macOS arm64 ZIP and its matching `.zip.sha256` file to the
   same folder. Keep the original ZIP for verification. If your browser
   expands it automatically, restore the ZIP from the Trash or download
   it again with automatic opening turned off. Recompressing the app
   changes the checksum.
2. In Finder, Control-click the folder and choose **New Terminal at Folder**
   under **Services**. Replace `1.2.3` in this example with the version you
   downloaded.

   ```sh
   shasum -a 256 -c Vein-1.2.3-macos-arm64.zip.sha256
   ```

3. Check that the output names the ZIP and ends in `OK`. If it fails,
   stop and download both files again from the same release.
4. Double-click the verified ZIP in Finder. Drag the newly extracted
   **Vein.app** to **Applications** and open it there. If macOS blocks the
   app, leave its protections on and see [Troubleshooting](#troubleshooting).

## Open a page

Choose **File → Open Location…** (**Command-L**) to focus the address field.
Enter `https://example.org` and press **Return**. Look for the heading
“Example Domain” and check the address before following a link. The address
field accepts HTTP and HTTPS web addresses. A bare domain such as
`example.org` uses HTTPS. Enter `http://` explicitly if the site requires
an unencrypted connection.

To make Vein your default browser, go to **System Settings → Desktop & Dock →
Default web browser** and choose **Vein**. You can change it back there at
any time. HTTP and HTTPS links from other apps open in a regular tab, even
when you're using a private window. If Vein is already running, a new tab
opens and the previous page stays open.

## Browsing and shortcuts

| Command | Shortcut |
| --- | --- |
| File → Open Location… | Command-L |
| View → Move Focus Between Page and Address Bar | F6 |
| History → Back / Forward | `Command-[` / `Command-]` |
| View → Reload Page / Stop Loading | Command-R / Command-Period |
| File → New Tab / Close Tab | Command-T / Command-W |
| Window → Show Next Tab / Show Previous Tab | Control-Tab / Control-Shift-Tab |
| Window → Tabs / Show Last Tab | Command-1 through Command-8 / Command-9 |
| File → Close Window | Command-Shift-W |
| Edit → Select All / Cut / Copy / Paste | Command-A / Command-X / Command-C / Command-V |
| Edit → Undo / Redo | Command-Z / Command-Shift-Z |
| Vein → Settings… | Command-Comma |
| Vein → Quit Vein | Command-Q |

### Tabs and links

Command-click a link to open it in a background tab. Control-click a link
for **Copy Link** or **Open Link in New Tab**. Each tab has its own
**Back** and **Forward** history.

Drag a tab to reorder it, or Control-click it and choose **Move Tab Left**
or **Move Tab Right**. Closing the last tab opens a fresh start page.
Use **Close Window** to close the whole window.

### Find and zoom

Choose **Edit → Find…** (**Command-F**) and enter text. Use **Find Next**
(**Command-G**) or **Find Previous** (**Command-Shift-G**) to move between
matches. **Escape** closes Find.

Use **View → Zoom In** (**Command-Plus**) or **Zoom Out** (**Command-Minus**)
to adjust the current tab from 50% to 200%. **Actual Size** (**Command-0**)
resets it to 100%.

### Search the web

Use the menu beside the address field to choose **Google** (the default)
or **DuckDuckGo**. Type search terms and press **Return** to send them to
the selected provider over HTTPS. Typing, pasting and cancelling an edit
send no search request. Vein does not retry a failed page load as a search.

A single word can be a search. For an internal site, enter its full URL,
including `https://`. To disable address-field searches, choose **Search Off**
in the same menu or under **Vein → Settings… → Search provider**. Your choice
applies to the next search in every window and survives a restart.

You can still visit a search website directly. Opening a results page
from a bookmark, history or a restored tab can send the query again,
even with search off.

### Bookmarks and history

Choose **Bookmarks → Bookmark This Page…** (**Command-D**). Check the title
and URL, then choose **Save**. On a saved page the star fills in and the
command changes to **Edit Bookmark…**.

In **Bookmarks → Show Bookmarks** (**Command-Option-B**), search by title
or URL. Select a result and choose **Open**, **Open in New Tab**, **Edit…**
or **Remove**.

Use **History → Show All History** (**Command-Y**) to search titles and
URLs. Check **Visited** to distinguish repeated visits. **Delete Visit**
removes only the selected record. Bookmarks stay in place.

### Downloads and uploads

Choose a name and folder when saving a download. **View → Show Downloads**
(**Command-Option-L**) shows progress in this window, even after you close
the source tab. Choose **Cancel** to stop a transfer, **Retry** when
available after a failure or **Show in Finder** for a completed file.
Closing the window cancels unfinished downloads and clears its list.

To upload, check which site is asking, then choose only the files you
want to share. Cancel the picker to share none.

### Recover tabs

Choose **History → Reopen Closed Tab** (**Command-Shift-T**). Repeat to
work backwards through up to 20 recently closed tabs in this window.

Vein starts fresh by default. In **Vein → Settings…**, select **Reopen
previous tabs at startup** to reopen regular tabs after quitting. Vein
saves recovery information while you browse even with this setting off.
After an unexpected exit, choose **Restore Tabs** or **Start Fresh** if
prompted.

Recovery can reload up to 128 regular web addresses. It skips private
tabs and pages that require resubmitting a form. Save unfinished work
before closing a page.

## What Vein stores

Normal windows share a local profile on this Mac. Vein keeps its records
in `~/Library/Application Support/Vein/profile.plist`. WebKit manages website
data separately. Removing the app leaves both kinds of data on the Mac.

| Data | What can remain after you quit |
| --- | --- |
| Browsing records | Bookmarks, page titles, addresses, visit times and tab recovery information. A search results address can contain your search terms. |
| Preferences | Search and startup choices and site permissions you ask Vein to remember. |
| Website data | Cookies, site storage and cached content. A site can keep you signed in across launches. |
| Saved files | Downloads in the folders you chose. Delete the files in Finder when you no longer need them. |

### Private windows

Choose **File → New Private Window** (**Command-Shift-N**). Check for
**Private** in the toolbar. Select it for a reminder of what Vein keeps.
Private tabs stay out of history, recently closed tabs and session recovery.

Private windows share a temporary session separate from regular logins.
Close **all** private windows to discard its cookies, site storage, cache
and temporary permissions. **Files you save and bookmarks you create
remain.** Search and startup preferences are shared with regular windows.

Private browsing does not hide requests from the sites you visit. Your
search provider still receives searches you submit. Signing in can
associate your activity with an account.

### Site permissions

Check the site and the device it wants to use. **Allow** or **Don’t Allow**
answers a camera or microphone request. Select **Remember for this site**
to save the choice in a regular window. macOS can still block access.

Use **Stop camera** or **Stop microphone** in the toolbar to end capture.
To revoke a saved choice, open **Vein → Settings… → Site Permissions…**
in a regular window. Select the entry and choose **Forget Selected**.
This stops capture for that site and lets Vein ask again.

If a page asks to open a link in another app, check the requesting site.
Choose **Cancel** to stay in Vein or **Open** to hand the link to macOS.

### Clear browsing data

Close affected pages first so they can't immediately save new data. In a
regular window, open **Vein → Settings… → Clear Browsing Data…**.
Leave **All sites** selected to clear any of these categories for all time.

- **Browsing history** includes recently closed tabs and session recovery.
- **Cookies and site storage** can sign you out and remove offline data.
- **Cached images and files** removes saved copies of web content.
- **Site permissions** removes remembered decisions.

Choose **Clear Selected…**, review the list, then choose **Clear Data** or
**Cancel**. Bookmarks and downloaded files stay in place.

For a single site, select its name instead of **All sites**. Choose
**Reset Site…**, then **Reset Site** to remove its cookies, storage, cache
and permissions. This can sign you out of subdomains that WebKit groups
with the site. Your visits remain in history.

**Restore Defaults** in Settings selects Google and a fresh start page.
It keeps browsing records, site permissions and files.

## Upgrade Vein

Check [Vein releases](https://github.com/gordysc/vein/releases) for a newer
version. [Download and verify it](#install-vein), quit Vein with **Command-Q**
and replace the entire app in **Applications**. Leave your profile and
WebKit data in place. Reopen Vein and check your bookmarks and settings.
See [Install, upgrade and remove](packaging.md#install-upgrade-and-remove)
for details on what stays behind if you uninstall.

Install macOS and Safari updates through **System Settings → General →
Software Update** to keep the system WebKit up to date.

## Troubleshooting

- **No app in the download.** Look for the macOS arm64 ZIP. GitHub's source
  archives contain code. Until a V1 app is published, only the
  [developer build](../README.md#build-and-run) is available.
- **macOS blocks the app.** Check the system requirements, download source
  and checksum. If the verified app still won't open, report the message
  without bypassing the warning.
- **Vein is missing from the browser list.** Open the installed app from
  **Applications**, then reopen System Settings and search for
  “Default web browser”.
- **Server not found.** Check the full address and your connection, then
  choose **Retry**. If Vein reports a certificate error, go back.
- **The page stopped working.** Choose **Retry** to reload the page.
- **Words stay in the address field.** Check your search setting or enter a
  full web address.
- **Vein is using a temporary profile.** Changes and sign-ins won't survive
  a restart. Quit any other copies of Vein and reopen it. If the warning
  persists, check the version and available disk space. Keep the original
  profile intact.

For a bug or feature request, [choose an issue form](https://github.com/gordysc/vein/issues/new/choose).
Find the app version, build and WebKit version in **Vein → About Vein**.
Include these, your macOS version and steps to reproduce the problem.
Remove private addresses, names, paths and secrets from text and screenshots.

**Security problem?** Follow the [private contact instructions](../CONTRIBUTING.md#open-an-issue).
Use a public **Task** only to ask for a private contact. Keep details,
logs and reproduction steps private.
