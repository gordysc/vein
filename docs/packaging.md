# Package Vein for macOS

Vein runs on Apple silicon (arm64) with macOS 15.0 or later. It uses the
system AppKit and WebKit frameworks. The installed app needs neither Blood
nor Xcode. **Public distribution is on hold until Developer ID signing and
notarization can be completed and tested.**

## Build a local test ZIP

Use the [build prerequisites](../README.md#build-and-run) and the complete
Blood 0.0.25 toolchain on PATH, including the notice files beside the compiler.
Packaging disables automatic downloads and ignores `BLOOD_TOOLCHAIN` overrides.
From the repository root at a clean, already tagged commit, run the following
with the actual tag in place of the example.

```sh
scripts/package.sh v1.2.3
(cd build && shasum -a 256 -c Vein-1.2.3-macos-arm64-local.zip.sha256)
```

Expect `Vein-1.2.3-macos-arm64-local.zip: OK`. The ZIP and its SHA-256 file
are both under `build/`. The ad hoc signature is for testing on the build
Mac only. Do not distribute the local ZIP or bypass macOS protections.

Tags use `vMAJOR.MINOR.PATCH` with no leading zeros, major 1–9999 and minor
and patch 0–99. The script checks that the tag resolves to HEAD and rejects
staged, unstaged and untracked changes. It builds a fresh export of that
commit, excluding ignored files. The two bundle versions are the tag without
`v`. The bundle records the full commit ID in `VeinSourceRevision` and
its Git tree ID in `VeinSourceTree`. Compare a V2 package with the
[tested tree and release record](release-candidate.md#verify-a-v2-upgrade).
The app includes
the Vein icon, `Contents/Resources/LICENSE` and the toolchain notices in
`Contents/Resources/Blood/`.

`make test` exercises packaging in a temporary local Git repository with
synthetic tags. It verifies the extracted bundle, its signature, version,
architecture, notices and checksum. It simulates the release checks offline
with an ad hoc signature. It needs no signing credentials.

## Distribution build for authorized maintainers

Only use this mode when authorized to send the app to Apple. Use a trusted
checkout and build Mac with Xcode, a Developer ID Application certificate
and private key in Keychain, and a stored `notarytool` Keychain profile.
Set `VEIN_SIGNING_IDENTITY` to the identity reference and `VEIN_NOTARY_PROFILE`
to the profile name in the local environment. Keep passwords, keys, account
details and service logs out of the repository, command history and CI.

```sh
scripts/package.sh v1.2.3 --release
(cd build && shasum -a 256 -c Vein-1.2.3-macos-arm64.zip.sha256)
```

The script requests a secure timestamp and hardened runtime, checks the
Developer ID Application signature, submits a ZIP to Apple and waits for
acceptance. It staples the ticket to the app and creates a new ZIP. It
extracts that ZIP and checks the signature, ticket and macOS distribution
assessment before writing the deliverables. It never publishes them. Stop
on any error. A previous build may still be in the output directory.

For builds with the site permissions feature (`native/Permissions.m`), release
signing requires camera and microphone usage descriptions and adds only the
camera and audio input entitlements. Vein still requires site consent and
macOS authorization. Builds without that feature receive neither entitlement.

For a rejected submission, inspect Apple's history and log privately on the
authorized Mac. Use the matching submission ID from the history and save
the log outside the checkout. Keep both outputs private.

```sh
xcrun notarytool history --keychain-profile "$VEIN_NOTARY_PROFILE"
xcrun notarytool log "$submission_id" "$private_log_path" --keychain-profile "$VEIN_NOTARY_PROFILE"
```

## Install, upgrade and remove

1. On a clean supported Mac with normal security settings, download the
   distribution ZIP and its matching `.sha256` file to the same folder.
   If Safari expands the ZIP automatically, restore the original ZIP from
   the Trash or download it again with automatic opening turned off.
   In Terminal, run this in the download folder with the actual version.

   ```sh
   shasum -a 256 -c Vein-1.2.3-macos-arm64.zip.sha256
   ```

   Stop unless the matching ZIP reports `OK`.
2. Expand the verified ZIP in Finder. Drag `Vein.app` to Applications and launch it
   there. If macOS blocks it, stop and report the failure.
3. To upgrade, quit Vein with Command-Q. Before the first V2 launch,
   [back up the V1 profile](quick-start.md#keep-a-way-back-to-v1).
   Replace the entire app in Applications
   with the verified new copy. Keep the same macOS account and leave its
   Library alone.
4. To uninstall, quit Vein and move the app to the Trash. This leaves user
   data in place. V1 and V2
   keep `profile.plist`, its recovery copy `recovery.plist` and the lock
   file `profile.lock` in `~/Library/Application Support/Vein/`. Keep the
   whole folder together for a reinstall. WebKit manages site data
   separately. Depending on the macOS version, check
   `~/Library/WebKit/` and `~/Library/HTTPStorages/` for `org.gordysc.vein`
   data, including sign-in sessions. macOS can retain caches, preferences
   and camera or microphone choices. Downloads remain where the user saved them.

## Release acceptance check

Use a disposable account on a clean Apple silicon Mac with no developer
tools. Install a previously signed version as above. Check that WebKit renders
the bundled start page and its icon. Change a persistent setting, quit with
Command-Q and upgrade to the candidate. Relaunch, verify the setting and
load the start page again. Quit, uninstall and check that the profile remains.

On a second test Mac with a loopback fixture server, repeat the upgrade
with a bookmark to the local page and open it after relaunch.

For signed builds with site permissions, use a disposable account, approved
test devices and an HTTPS fixture that neither records nor transmits media.
Test the camera and microphone separately and together.

1. Record the order of the first-use prompts. Allow the device in macOS
   when prompted. Check the origin and device in Vein's prompt, deny the
   site without remembering the choice and verify capture never starts.
2. Load a fresh document, request capture again and save an Allow in Vein.
   Grant macOS access if prompted. Verify capture starts with both approvals.
3. Quit Vein. In **System Settings → Privacy & Security**, turn off Vein's
   access to the device under **Camera** or **Microphone**. Relaunch and
   verify the site's saved Allow cannot start capture.
4. Quit, turn access back on and relaunch. Verify the toolbar identifies
   active and muted devices. Choose Stop and confirm capture ends and
   cannot restart in the same document. Forget the saved site choice and
   verify a new document prompts again.

Record both versions, macOS version, checksum result and any failures.
Keep paths and browsing data out of shared logs.
A local ad hoc build cannot prove this distribution check.
