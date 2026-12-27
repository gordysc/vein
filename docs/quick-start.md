# Vein V1 quick start

**V1 is in development.** There is no public V1 download yet. This guide
describes the planned release. The installation and upgrade steps apply
once a signed, notarized build is available. To try the current code, see
[Build and run](../README.md#build-and-run).

## Install Vein

You need an Apple silicon Mac (arm64) running macOS 15 or later. Check the
chip and macOS version in **Apple menu → About This Mac**. The packaged app
uses the Mac's own WebKit and needs no developer tools or Blood installation.

1. Once V1 ships, open [Vein releases](https://github.com/gordysc/vein/releases).
   Download the macOS arm64 ZIP and its matching `.zip.sha256` file to the
   same folder. Keep the original ZIP for verification. If your browser
   expands it automatically, restore the ZIP from the Trash. You can also
   turn off automatic opening and download the ZIP again. A new ZIP made
   from the app will have a different checksum.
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

To make Vein your default browser, open **System Settings → Desktop & Dock**.
Under **Default web browser**, choose **Vein**. You can change it back there
at any time. Web links from other apps open in a regular tab, even if you
have a private window open. If Vein is already open, the link opens in
a new tab and your previous page stays open.

## Browsing and shortcuts

| Command | Shortcut |
| --- | --- |
| File → Open Location… | Command-L |
| View → Move Focus Between Page and Address Bar | F6 (Fn-F6 on some keyboards) |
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

Drag a tab within its window to reorder it. If the tab strip scrolls,
the tab can drift away from the pointer. To move a tab one place,
Control-click it and choose **Move Tab Left** or **Move Tab Right**.

**Close Tab** opens a fresh start page if you close the last tab.
**Close Window** cancels that window's unfinished downloads. Vein quits
when you close the last window.

Use the speaker button on a tab to mute or unmute its audio or video.
Press **Escape** to leave full screen. See [media controls and format
limits](media.md#format-and-control-limits).

### Text and clipboard

Select text on the page or in the address field and press **Command-C**
to copy it. **Cut** and **Paste** require an editable field. Check which
field has focus before you paste. A website can read text you paste into
its forms. Pasting into the address field does not open a page or start
a search.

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
the selected provider over HTTPS. Vein sends no search request as you type,
paste or cancel an edit. Failed page loads never trigger a search.

A single word can be a search. For an internal site, enter its full URL,
including `https://`. A dot or slash can change how Vein reads your text.
For example, `node.js` and `intranet/docs` count as addresses. Phrases
such as `node.js tutorial` and `km/h to mph` count as searches. Vein can
reject text such as `user@host` or `site:example.org cats` without a search.

To disable address-field searches, choose **Search Off**
in the same menu or under **Vein → Settings… → Search provider**. Your choice
applies to the next search in every window and survives a restart.

**Search Off** applies to the address field. You can still use a search
website directly. Opening a results page from a bookmark, history or a
restored tab can send the query again, even with search off.

### Bookmarks and history

Choose **Bookmarks → Bookmark This Page…** (**Command-D**). Check the title
and URL, then choose **Save**. On a saved page the star fills in and the
command changes to **Edit Bookmark…**.

In **Bookmarks → Show Bookmarks** (**Command-Option-B**), search by title
or URL. Select a result and choose **Open**, **Open in New Tab**, **Edit…**
or **Remove**.

Vein keeps the **1,000 most recent visits** in history. Repeat visits
count separately. Each new visit beyond the limit replaces the oldest.
Vein skips private visits, failed loads and addresses longer than 16,384
bytes, including any fragment after `#`.

Use **History → Show All History** (**Command-Y**) to search titles and
URLs. Searches in History and Bookmarks filter local records without
contacting a search provider. Check **Visited** to distinguish repeated
visits. **Delete Visit** removes only the selected record. Bookmarks stay
in place.

### Downloads and uploads

Choose a name and folder when saving a download. **View → Show Downloads**
(**Command-Option-L**) shows progress in this window, even after you close
the source tab. Choose **Cancel** to stop a transfer, **Retry** when
available after a failure or **Show in Finder** for a completed file.
Closing the window cancels unfinished downloads and clears its list.

To upload, check which site is asking, then choose only the files you
want to share. Cancel the picker to share none.

### Recover tabs

Save unfinished work before you close a page. Recovery reloads addresses
and skips private tabs and pages that require a form to be sent again.

Choose **History → Reopen Closed Tab** (**Command-Shift-T**). Repeat to
work backwards through up to 20 recently closed tabs in this window.

Vein starts fresh by default. In **Vein → Settings…**, select **Reopen
previous tabs at startup** to reopen regular tabs after quitting. Vein
saves recovery information while you browse even with this setting off.
After an unexpected exit, choose **Restore Tabs** or **Start Fresh** if
prompted.

## What Vein stores

Regular windows share a local profile in `~/Library/Application Support/Vein/`.
Vein saves its records in `profile.plist` and keeps a recovery copy in
`recovery.plist` when space permits. The `profile.lock` file prevents two
copies of Vein from changing the profile at once. WebKit manages website
data separately. Removing the app leaves the profile and website data on
the Mac.

| Data | What can remain after you quit |
| --- | --- |
| Browsing records | Bookmarks, page titles, addresses, visit times and tab recovery information. A search results address can contain your search terms. |
| Preferences | Search and startup choices and site permissions you ask Vein to remember. |
| Website data | Cookies, site storage and cached content. A site can keep you signed in across launches. |
| Saved files | Downloads in the folders you chose. Delete the files in Finder when you no longer need them. |

### Private windows

**Saved files and bookmarks remain on disk.** Private and regular windows
share search and startup preferences. Sites can see your IP address, and
your search provider still receives searches you submit. If you sign in,
the site can associate your activity with your account.

Choose **File → New Private Window** (**Command-Shift-N**). Check for
**Private** in the toolbar. Select it for a reminder of what Vein keeps.
Private tabs stay out of history, recently closed tabs and session recovery.
Downloads appear only in the private window that started them. Its list
disappears when you close that window. Vein does not clear the macOS
clipboard, so text and links you copied can remain there.

Private windows share a temporary session separate from regular logins.
Close **all** private windows to discard its cookies, site storage, cache
and temporary permissions.

### Site permissions

Check the site and the device it wants to use. Choose **Allow** or
**Don’t Allow** for the current camera or microphone request. To save
your choice in a regular window, first select **Remember for this site**.
macOS can still block access.

Use **Stop camera** or **Stop microphone** in the toolbar to end capture.
The current page loses access even if you saved **Allow**. Reload the
page to use the device again.

To revoke a saved choice, open **Vein → Settings… → Site Permissions…**
in a regular window. Select the entry and choose **Forget Selected**.
This stops capture for that site and lets Vein ask again. See
[Site permissions on macOS](permissions.md) for system limits.

If a page asks to open a link in another app, check the requesting site.
Choose **Cancel** to stay in Vein or **Open** to hand the link to macOS.

### Clear browsing data

**You can lose offline data and be signed out of sites.** Bookmarks and
downloaded files stay in place. Close affected pages first so they can't
immediately save new data. In a regular window, open **Vein → Settings… →
Clear Browsing Data…**.

To clear data for all time, leave **All sites** selected. Select one or
more categories.

| Category | What Vein removes |
| --- | --- |
| Browsing history | Visits, recently closed tabs and session recovery records |
| Cookies and site storage | Sign-in cookies, site preferences and offline data |
| Cached images and files | Saved copies of web content |
| Site permissions | Remembered decisions |

Choose **Clear Selected…**, review the list, then choose **Clear Data** or
**Cancel**. If Vein reports **Some data still needs attention**, close the
affected pages and retry the listed categories.

A site reset can also sign you out of subdomains that WebKit groups with
the site. Your visits remain in history. Select the site's name instead
of **All sites**. Choose **Reset Site…**, then **Reset Site** to remove
its cookies, storage, cache and permissions.

**Restore Defaults** in Settings selects Google and a fresh start page.
It keeps browsing records, site permissions and files.

## Known limits

- **Windows and recovery.** Use tabs for additional regular pages. The
  only command to open another window is **New Private Window**. A session
  can restore up to 128 regular web addresses. History keeps the newest
  1,000 visits.
- **Find.** Vein searches visible text in the main HTML page. It skips
  embedded frames, shadow DOM, form values and PDFs.
- **Site access.** Only the main HTTPS page in the active tab can request
  camera or microphone access. Embedded frames cannot. Vein does not
  request location access from macOS or provide controls for website
  notifications or screen sharing.
- **Links to other apps.** Vein can hand off `mailto:`, `tel:`, `sms:`,
  `facetime:` and `facetime-audio:` links from web pages. Other app links
  are blocked.
- **Downloads.** **Retry** starts the download again from the beginning.
- **Media.** Playback depends on system WebKit. Vein adds no codecs or
  support for protected media. The tab speaker controls standard web audio
  and video elements. Some custom players can still produce sound.
- **Updates.** Vein has no automatic update check. [Check for upgrades](#upgrade-vein)
  separately from macOS updates.

## Upgrade Vein

Check [Vein releases](https://github.com/gordysc/vein/releases) for a newer
version. [Download and verify it](#install-vein).

Quitting cancels unfinished downloads. Wait for them to finish and save
your work. To keep eligible tabs, select **Reopen previous tabs at startup**
in **Vein → Settings…** before you quit.

Quit Vein with **Command-Q**. Replace the entire app in **Applications**.
Leave your profile and WebKit data in place. Reopen Vein and check your
bookmarks and settings.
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
- **Connection blocked.** Check the site named in the warning. Choose
  **Go Back** if Vein can't verify its certificate.
- **Server not found.** Check the full address and your connection, then
  choose **Retry** if available.
- **The page stopped working.** Choose **Retry** if available. Vein avoids
  resubmitting forms.
- **Words stay in the address field.** Check for **Search Off**. If search
  is on, [start with a plain word](#search-the-web) or enter a full URL.
- **Vein is using a temporary profile.** Vein cannot save bookmarks or
  preferences. Search is off, and **Site Permissions…** and **Clear Browsing
  Data…** are unavailable. Sign-ins expire when you quit. Close any other
  copies of Vein and reopen it. If the warning persists, check the version
  and available disk space. Keep the original profile intact.

**Issues are public.** Keep security details out of public reports.
Remove private addresses, names, paths and secrets from text and screenshots.

**Security problem?** Follow the [private contact instructions](../CONTRIBUTING.md#open-an-issue).
Use a public **Task** only to ask for a private contact. Keep details,
logs and reproduction steps private.

For a bug or feature request, [choose an issue form](https://github.com/gordysc/vein/issues/new/choose).
Find the app version, build and WebKit version in **Vein → About Vein**.
Include these, your macOS version and steps to reproduce the problem.
