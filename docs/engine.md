# Vein V1 desktop and engine

The [maintainer decision in #2](https://github.com/gordysc/vein/issues/2#issuecomment-8118118662)
sets the first target at **macOS 15.0 or newer on Apple silicon (arm64)**.
Blood 0.0.25 owns application logic. A small Objective-C bridge hosts the
system WebKit `WKWebView` in an AppKit window.

This gives Vein a maintained renderer, JavaScript runtime and network stack
without shipping an engine binary. The minimum matches Blood's supported Mac
build host. The tradeoff is that WebKit features and patches vary by system
version. Bundling Chromium would give Vein control of the engine version,
but would also require distributing the engine and delivering its security
updates. System WebKit fits the first desktop without adding that release work.

Users should install macOS and Safari updates through **System Settings
→ General → Software Update**. Apple ships [WebKit fixes in Safari updates](https://support.apple.com/en-us/150293)
as well as OS updates. Maintainers should check [Apple security releases](https://support.apple.com/en-us/100100)
for each supported OS and raise the minimum if Apple stops delivering fixes.
Updating Vein alone cannot patch system WebKit.

## Reproduce the offline proof

Use a logged-in Mac desktop with Blood 0.0.25 on `PATH` and Xcode or its
Command Line Tools selected. From the repository root, run

```sh
cd examples/engine
blood --version
blood check
blood lint
blood test
./smoke.sh
```

The smoke script builds in a temporary directory, checks arm64 and the Mach-O
minimum of 15.0 and runs with a temporary home. macOS can still write
WebKit preferences outside that directory. The script uses a unique executable
name and removes its new preferences domain and temporary directory on exit.
WebKit helper processes can leave small per-run caches in the macOS user
cache and temporary directories. The script leaves those to macOS.

The proof ran on macOS 27.3 arm64. Execution on macOS 15 remains unverified.

A small window opens briefly. Expect exit status 0 and
`PASS: title received, view rendered and closed`. To keep a binary for
inspection, run `./build.sh` and then `xcrun otool -L .blood/engine`.

[Blood](../examples/engine/src/engine.blood) supplies inline HTML to
`engine_show`. The page changes its title from `Loading` to `Vein · ready`
only after measuring the heading and reading its rendered text. The
[bridge](../examples/engine/engine.m) observes `WKWebView.title` and calls
Blood's `engine_title_changed` on the main thread. Both calls borrow UTF-8
bytes and a length for the duration of the call. Blood decides which title
counts. The bridge checks that WebKit returns a snapshot with positive
dimensions, removes the observer and closes the visible window. A 15-second
timer ends the wait if the expected callback never arrives.

The page has no base URL or external resources. The view uses a new
nonpersistent store and exposes no script message handlers. This exercises
real layout, title delivery and shutdown. It does not test live sites or
compare image pixels.

## What V1 still needs

- **Isolation.** [WebKit's process model](https://docs.webkit.org/Deep%20Dive/Architecture/WebKit2.html)
  separates the UI from sandboxed web content. A network process handles
  requests and storage. WebKit controls process reuse. Do not assume one
  process per tab or origin. Keep trusted controls in AppKit, restrict
  navigation to allowed schemes and handle content process termination.
- **TLS errors.** Keep system server trust evaluation. In the
  [navigation delegate](https://developer.apple.com/documentation/webkit/wknavigationdelegate),
  use default handling for server trust challenges, reject deprecated TLS
  and surface failed loads with a safe way back. Never supply credentials
  to override a certificate error. Verify untrusted certificates stop
  navigation before release ([#6](https://github.com/gordysc/vein/issues/6)).
- **Storage.** Choose a [website data store](https://developer.apple.com/documentation/webkit/wkwebsitedatastore)
  before constructing each view. Reuse a UUID-backed persistent store per
  normal profile and a fresh in-memory store per private session. Drop all
  references when its last tab closes. Vein must separately exclude private
  data from its history, logs and recovery files.
- **Permissions.** [WKUIDelegate](https://developer.apple.com/documentation/webkit/wkuidelegate)
  can allow, deny or prompt for camera and microphone by origin and frame.
  Omitting the callback defaults to a prompt. Respect OS denials. The public
  geolocation decision callback requires macOS 27. On macOS 15, verify
  unsupported capabilities including location, notifications and clipboard
  cannot grant access unexpectedly. Failure to enforce denial blocks
  [#19](https://github.com/gordysc/vein/issues/19).
- **Downloads.** A navigation action or response can become a `WKDownload`.
  Attach a [download delegate](https://developer.apple.com/documentation/webkit/wkdownloaddelegate)
  in both paths. Treat the suggested name as untrusted. Supply a new file
  URL in a writable directory after user approval, or return nil to cancel.
  Test cancellation, failure and filename conflicts before enabling saves.

## Build and distribution

The [manifest](../examples/engine/package.blood) has no package dependencies.
Blood compiles the Objective-C file with ARC and links AppKit, Foundation
and WebKit. These frameworks, CoreFoundation, libSystem and the Objective-C
runtime come with macOS. Users need neither a separate Blood installation
nor a WebKit download.

Ship Vein's own executable and resources. Keep the [Vein MIT notice](../LICENSE)
and the Blood toolchain's MIT and applicable third-party notices with
distributed code. Leave Apple's frameworks and SDK on the system. Follow
[Apple's Xcode and distribution agreements](https://developer.apple.com/support/terms/)
for the chosen channel. The proof is a local executable. Packaging, signing,
notarization and release verification remain separate work.
