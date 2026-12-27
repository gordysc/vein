# Vein V1 quick start

**V1 is in development.** There is no public V1 download yet. This guide
describes the planned release. The installation and upgrade steps apply
once a signed, notarized build is available. To try the current code, see
[Build and run](../README.md#build-and-run).

For the next version, see the [V2 upgrade and switching guide](switching.md).
It covers [bookmark transfers](switching.md#bring-your-bookmarks) and
[changes to windows and tabs](switching.md#work-with-windows-and-tabs).
The instructions below describe V1.

## Install Vein

You need an Apple silicon Mac (arm64) with macOS 15 or later. Check the
chip and macOS version in **Apple menu → About This Mac**. The packaged app
uses the Mac's own WebKit and needs no developer tools or Blood installation.

1. Once V1 ships, open [Vein releases](https://github.com/gordysc/vein/releases).
   Download the macOS arm64 ZIP and its `.zip.sha256` file to the same
   folder. Keep the original ZIP for the checksum test. If your browser
   expands it automatically, restore the ZIP from the Trash. If you cannot
   restore it, turn off automatic expansion. Then download the ZIP again.
   If you make a new ZIP from the app, the checksum will differ.
2. In Finder, Control-click the folder. Choose **Services → New Terminal
   at Folder**. Replace `1.2.3` in this example with the version you
   downloaded. Run the command.

   ```sh
   shasum -a 256 -c Vein-1.2.3-macos-arm64.zip.sha256
   ```

3. Make sure the output names the ZIP and ends in `OK`. If the test fails,
   do not open the ZIP. Download both files again from the same release.
   Repeat the test.
4. Double-click the ZIP in Finder. Drag the new **Vein.app** to
   **Applications**. Open it there. If macOS blocks the app, leave its
   protections on. See [Troubleshooting](#troubleshooting).

## Open a page

Choose **File → Open Location…** (**Command-L**) to focus the address field.
Enter `https://example.org`. Press **Return**. Look for the heading
“Example Domain”. Check the address before you follow a link. The address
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

Drag a tab within its window to reorder it. In V1, the tab can drift
from the pointer when the strip scrolls.
[V2 fixes this](switching.md#reorder-tabs).
To move a tab one place, Control-click it. Choose **Move Tab Left**
or **Move Tab Right**.

**Close Tab** opens a fresh start page if you close the last tab.
**Close Window** cancels that window's unfinished downloads. Vein quits
when you close the last window.

Use the speaker button on a tab to mute or unmute its audio or video.
Press **Escape** to leave full screen. See [media controls and format
limits](media.md#format-and-control-limits).

### Text and clipboard

Select text on the page or in the address field. Press **Command-C**
to copy it. **Cut** and **Paste** require an editable field. Check which
field has focus before you paste. A website can read text you paste into
its forms. A paste into the address field does not open a page or start
a search.

### Find and zoom

Choose **Edit → Find…** (**Command-F**). Enter text. Use **Find Next**
(**Command-G**) or **Find Previous** (**Command-Shift-G**) to move between
matches. **Escape** closes Find.

Use **View → Zoom In** (**Command-Plus**) or **Zoom Out** (**Command-Minus**)
to adjust the current tab. Zoom ranges from 50% to 200%.
**Actual Size** (**Command-0**) resets it to 100%.

### Search the web

Use the menu beside the address field to choose **Google** (the default)
or **DuckDuckGo**. Type search terms. Press **Return** to send them to
the selected provider over HTTPS. Vein sends no search request as you type,
paste or cancel an edit. Failed page loads never trigger a search.

A single word can be a search. For an internal site, enter the full URL
with `https://`. A dot or slash can change how Vein reads your text.
For example, `node.js` and `intranet/docs` count as addresses. Phrases
such as `node.js tutorial` and `km/h to mph` count as searches. Vein can
reject text such as `user@host` or `site:example.org cats` without a search.

To disable address-field searches, choose **Search Off** in the same menu.
You can also select it under **Vein → Settings… → Search provider**.
Your choice applies to the next search in every window and survives a restart.

**Search Off** applies to the address field. You can still use a search
website directly. If you reopen a results page, the provider can receive
the query again. This includes bookmarks, history and restored tabs.

### Bookmarks and history

Choose **Bookmarks → Bookmark This Page…** (**Command-D**). Check the title
and URL. Choose **Save**. On a saved page the star fills in and the
command changes to **Edit Bookmark…**.

In **Bookmarks → Show Bookmarks** (**Command-Option-B**), search by title
or URL. Select a result. Choose **Open**, **Open in New Tab**, **Edit…**
or **Remove**.

Vein keeps the **1,000 most recent visits** in history. Repeat visits
count separately. Each new visit beyond the limit replaces the oldest.
Vein skips private visits, failed loads and addresses longer than 16,384
bytes. The byte count includes any fragment after `#`.

Use **History → Show All History** (**Command-Y**) to search titles and
URLs. Searches in History and Bookmarks filter local records. They do
not contact a search provider. Check **Visited** to distinguish repeated
visits. **Delete Visit** removes only the selected record. Bookmarks stay
in place.

### Downloads and uploads

Choose a name and folder for the download. **View → Show Downloads**
(**Command-Option-L**) shows progress in this window, even after you close
the source tab. Choose **Cancel** to stop a transfer. After a failure,
choose **Retry** if available. For a completed file, choose **Show in Finder**.
When you close the window, Vein cancels unfinished downloads and clears its list.

Before an upload, check which site wants the files. Choose only the files
you want to share. Cancel the picker to share none.

### Recover tabs

Save unfinished work before you close a page. Recovery reloads addresses.
It skips private tabs and pages that require you to submit a form again.

Choose **History → Reopen Closed Tab** (**Command-Shift-T**). Repeat to
work backwards through up to 20 recently closed tabs in this window.

Vein starts fresh by default. In **Vein → Settings…**, select **Reopen
previous tabs at startup** to reopen regular tabs when you restart. Vein
saves recovery information while you browse even with this setting off.
After an unexpected exit, choose **Restore Tabs** or **Start Fresh** if
prompted.

## What Vein stores

Regular windows share a local profile in `~/Library/Application Support/Vein/`.
Vein saves its records in `profile.plist` and keeps a recovery copy in
`recovery.plist` when space permits. The `profile.lock` file lets only one
copy of Vein change the profile at a time. WebKit manages website data
separately. If you remove the app, the profile and website data stay on the Mac.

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

Check the site and the device it wants to use. To save your choice in
a regular window, first select **Remember for this site**. Choose
**Allow** or **Don’t Allow** for the current camera or microphone request.
macOS can still block access.

Use **Stop camera** or **Stop microphone** in the toolbar to end capture.
The current page loses access even if you saved **Allow**. Reload the
page to use the device again.

To revoke a saved choice, open **Vein → Settings… → Site Permissions…**
in a regular window. Select the entry. Choose **Forget Selected**.
This stops capture for that site and lets Vein ask again. See
[Site permissions on macOS](permissions.md) for system limits.

If a page asks to open a link in another app, check which site made the request.
Choose **Cancel** to stay in Vein or **Open** to hand the link to macOS.

### Clear browsing data

**You can lose offline data and may need to sign in again.** Bookmarks and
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

Choose **Clear Selected…**. Check the list. Choose **Clear Data** or
**Cancel**. If Vein reports **Some data still needs attention**, close the
affected pages. Then retry the listed categories.

A site reset can also sign you out of subdomains that WebKit groups with
the site. Your visits remain in history. Select the site's name instead
of **All sites**. Choose **Reset Site…**. Confirm with **Reset Site** to remove
its cookies, storage, cache and permissions.

**Restore Defaults** in Settings selects Google and a fresh start page.
It keeps browsing records, site permissions and files.

## Known limits

- **Windows and recovery.** V1 has one regular window. Open more regular
  pages in tabs or use **New Private Window** for private browsing.
  V1 can restore up to 128 regular web addresses and keeps the newest
  1,000 visits in history.
  In V2, **File → New Window** (**Command-N**) opens another regular
  window. The 128-address limit applies across all windows. See
  [Recover regular windows in V2](recovery.md).
- **Find.** Vein searches visible text in the main HTML page. It skips
  embedded frames, shadow DOM, form values and PDFs.
- **Site access.** Only the main HTTPS page in the active tab can request
  camera or microphone access. Embedded frames cannot. Vein does not
  request location access from macOS or provide controls for website
  notifications or screen sharing.
- **Links to other apps.** Vein can hand off `mailto:`, `tel:`, `sms:`,
  `facetime:` and `facetime-audio:` links from web pages. Vein blocks
  other app links.
- **Downloads.** **Retry** starts the download again from the beginning.
- **Media.** Playback depends on system WebKit. Vein adds no codecs or
  support for protected media. The tab speaker controls standard web audio
  and video elements. Some custom players can still produce sound.
- **Updates.** Vein has no automatic update check. [Check for upgrades](#upgrade-vein)
  separately from macOS updates.

## Upgrade Vein

Before moving from V1 to V2, [protect your V1 profile](switching.md#upgrade-from-v1).
The steps below also apply to updates within V1.

Check [Vein releases](https://github.com/gordysc/vein/releases) for a newer
version. Follow the [download and checksum steps](#install-vein).

Vein cancels unfinished downloads when you quit. Wait for them to finish.
Save your work. To keep eligible tabs, select **Reopen previous tabs at
startup** in **Vein → Settings…** before you quit.

Quit Vein with **Command-Q**. Before opening V2 for the first time,
[save a copy of your V1 profile](#keep-a-way-back-to-v1).
Replace the entire app in **Applications**.
Leave your profile and WebKit data in place. Reopen Vein. Check your
bookmarks and settings.
See [Install, upgrade and remove](packaging.md#install-upgrade-and-remove)
for details on what stays behind if you uninstall.

Install macOS and Safari updates through **System Settings → General →
Software Update** to keep the system WebKit up to date.

### Keep a way back to V1

V2 upgrades your profile on first use. V1 cannot read the upgraded file.
The upgrade keeps your bookmarks, history, startup and search choices
(including **Search Off**), site permissions, saved tabs and WebKit store
identifier. The recovery copy changes as you browse.

1. Quit all copies of Vein. In Finder, choose **Go → Go to Folder…** and
   enter `~/Library/Application Support/`.
2. Copy the entire `Vein` folder to a secure, private location outside
   Application Support. Check that the copy contains `profile.plist`.
   Keep this copy untouched. Save the verified V1 ZIP or copy the
   entire V1 app to a separate folder before replacing it.
3. To go back, quit all copies of Vein. If you saved the verified V1
   ZIP, expand it first. Replace V2 in Applications with the saved V1
   app. In Finder, use **Get Info** to check the version before opening it.
4. Move the current `Vein` folder in Application Support aside. Copy the
   saved V1 folder back under the name `Vein`. Open V1 from Applications
   and check your bookmarks and settings. Do not combine files from the
   two versions or edit version numbers.

This restores records as of the backup. You lose later changes in the
restored copy and can bring back deleted visits and old permissions.
WebKit manages cookies and site storage separately. Returning to V1 cannot
undo changes to those data. Review site permissions before browsing.
Clear Browsing Data cannot erase copies you keep outside Vein. Remove
those copies when you no longer need them.

### Recover a damaged profile

If Vein reports an incompatible version, quit and use a compatible build.
For a damaged or missing `profile.plist`, quit Vein and copy the entire
folder somewhere safe first. In the original folder, move the damaged
file aside if present. Copy `recovery.plist` to `profile.plist`, keeping
the recovery file in place. Reopen Vein and check your records. If
the recovery file is missing or unreadable, restore a known good backup.

## Troubleshooting

- **No app in the download.** Look for the macOS arm64 ZIP. GitHub's source
  archives contain code. Until V1 ships, only the
  [developer build](../README.md#build-and-run) is available.
- **macOS blocks the app.** Check the system requirements, download source
  and checksum. If the app still won't open, report the message.
  Do not bypass the warning.
- **Vein is missing from the browser list.** Open the installed app from
  **Applications**. Reopen System Settings. Search for “Default web browser”.
- **Connection blocked.** Check the site named in the warning. Choose
  **Go Back** if Vein cannot confirm the site's identity.
- **Server not found.** Check the full address and your connection.
  Choose **Retry** if available.
- **The page stopped working.** Choose **Retry** if available. Vein avoids
  a second form submission.
- **Words stay in the address field.** Check for **Search Off**. If search
  is on, [start with a plain word](#search-the-web) or enter a full URL.
- **Vein is using a temporary profile.** Vein cannot save bookmarks or
  preferences. Search is off, and **Site Permissions…** and **Clear Browsing
  Data…** are unavailable. Sign-ins expire when you quit. Close any other
  copies of Vein. Restart Vein. If the warning persists, check the version
  and available disk space. Keep the original profile intact.

**Issues are public.** Keep security details out of public reports.
Remove private addresses, names, paths and secrets from text and screenshots.

**Security problem?** Follow the [private contact instructions](../CONTRIBUTING.md#open-an-issue).
Use a public **Task** only to ask for a private contact. Keep details,
logs and reproduction steps private.

For a bug or feature request, [choose an issue form](https://github.com/gordysc/vein/issues/new/choose).
Find the app version, build and WebKit version in **Vein → About Vein**.
Include these, your macOS version and steps to reproduce the problem.
