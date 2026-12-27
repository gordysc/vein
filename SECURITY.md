# Security and privacy

## Report a problem

[Request a private contact](https://github.com/gordysc/vein/issues/new?template=task.yml)
as described in [CONTRIBUTING.md](CONTRIBUTING.md). **The issue is public.**
Use “Request for private contact” as the title. The Task form requires three
fields. Use “Contact a maintainer privately” for Goal, “Private discussion”
for Scope and “A maintainer provides a private channel” for Done when.

Wait for a repository maintainer to provide that channel. Keep details,
patches, links and attachments out of public issues, comments and pull
requests. In private, include the affected Vein build, macOS and WebKit
versions, impact, expected behavior and minimal steps with synthetic data.
Omit personal browsing history, host names, account IDs, private paths,
credentials, cookies and raw diagnostic reports even in private.

## Get security updates

Vein V1 uses the system WebKit framework. Check Software Update in System
Settings → General for macOS and Safari updates. Follow the applicable
[Apple security notice](https://support.apple.com/100100) for any additional
steps, including background security improvements where offered. Install the
fixes, restart when prompted and reopen Vein. If Apple has no fix for your
macOS version, move to a version with the fix before resuming affected use.

Check [Vein releases](https://github.com/gordysc/vein/releases) separately
for application fixes. Follow the upgrade notice, including any minimum
macOS or Safari update. Quit Vein, replace the app with the verified release
and check its build after reopening. If a required fix is unavailable, stop
affected use. A development build has no release sign-off.

## Identify a build

On the Mac running the candidate, set `app` to the app under test. Record
both app identifiers, the OS version and build, and WebKit's bundle build.

```sh
app=build/Vein.app
plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"
plutil -extract CFBundleVersion raw "$app/Contents/Info.plist"
sw_vers -productVersion
sw_vers -buildVersion
plutil -extract CFBundleVersion raw /System/Library/Frameworks/WebKit.framework/Resources/Info.plist
otool -L "$app/Contents/MacOS/Vein" | grep '/System/Library/Frameworks/WebKit.framework/'
```

The last command checks how the executable links WebKit. Do not infer patch
status from the link-time version, a page's user agent or the framework
bundle build alone. Verify each required update using the relevant Apple
advisory and record the installation evidence separately. If a version or
fix cannot be verified, leave the candidate on hold.

## Maintainer response

1. Monitor [Apple security releases](https://support.apple.com/100100) for
   macOS, Safari and WebKit changes and review private reports. Before each
   release, match affected OS lines, engine builds and Vein versions against
   the advisories and record the evidence privately. Reproduce reports with
   disposable data. Pause affected distribution if safety is uncertain.
2. For a system fix, identify the required Apple update for each supported OS
   line and retest the same app after installation. Rebuilding alone cannot
   update system WebKit. If an OS line lacks a fix, require an upgrade and
   review the minimum OS in the bundle, build and documentation.
3. For a Vein fix, work privately until safe to disclose. Add a regression
   test, review the full change and assign a new version and build. In a clean
   checkout with the pinned Blood toolchain, run `make build` and `make test`
   in an isolated macOS test VM.
   Follow the [packaging procedure](docs/packaging.md) for an authorized signed and
   notarized build. Never distribute the local ad hoc build.
4. Repeat the [privacy checks](docs/privacy-checks.md) on the candidate,
   including previously failing cases. Require a passing full test suite,
   review and package verification before sign-off. Retain the tested commit
   and artifact digest.
5. Post a required-upgrade notice in the repository and release notes. Flag
   affected older releases. State who is affected, the urgency and safe
   interim action, the fixed Vein build and/or Apple update for each OS,
   where to obtain them and how to verify installation. If a fix is pending,
   give a next update time. Keep reproductions and identifying data private.
