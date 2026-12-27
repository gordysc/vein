# Site permissions on macOS

Vein asks before giving an HTTPS site camera or microphone access. The
window sheet shows the requesting origin (scheme, ASCII host and any
non-default port) and the device. Only the main frame of the selected tab
in the key window can ask. Vein rejects background tabs, subframes,
uncommitted pages, origin mismatches and overlapping prompts.

- Choose **Allow** or **Don’t Allow**. By default this answers one WebKit
  request. Vein makes no entry for later requests. WebKit can reuse access
  in the same document while capturing. Stop capture, switch tabs, navigate
  or close the tab to end the session. Dismissing a sheet, changing tabs,
  starting a new navigation or losing the web process cannot approve it.
- Check **Remember for this site** to save the answer in the normal profile
  until you forget it. Camera and microphone have separate entries. A
  combined request requires both. A saved denial blocks it, and Vein asks
  only about undecided devices. A nonpersistent view cannot read, save or
  change normal choices.
- **Vein → Site Permissions…** lists each saved choice. Select one and
  choose **Forget Selected**. This stops capture and dismisses pending
  requests for that origin in normal windows, keeping other saved choices.
  Vein asks again on the next eligible request. If you pressed **Stop**,
  the current page stays blocked until a new document loads.
- The toolbar shows **Stop camera**, **Stop microphone** or **Stop camera
  and microphone** while capture is starting, active or muted. Use it to
  cancel access even if the device fails to start. Stopping ends capture in
  this tab and blocks those devices until the next document commits, even
  if the site has a saved Allow. A failed navigation keeps the block in
  effect. macOS can still block access. Check
  **System Settings → Privacy & Security** for system permissions.

## Public WebKit capabilities

| Capability | macOS behavior |
| --- | --- |
| Camera, microphone, both | The shared WKUIDelegate routes `requestMediaCapturePermissionForOrigin` to Vein. Unknown capture types are denied. AVFoundation reports existing system restrictions. WebKit and macOS handle first-time system consent. WKWebView capture state observation and setters provide indication and stop controls. |
| Location | The public `requestGeolocationPermissionForOrigin` delegate callback starts on macOS 27. Vein returns deny. Earlier systems expose no equivalent public decision callback. Vein requests no location authorization. |
| Notifications | WKUIDelegate exposes no public website notification permission callback on macOS. Vein provides no notification bridge or push registration. |
| Clipboard | No public per-origin WKUIDelegate callback. Vein grants no persistent clipboard access. WebKit controls web clipboard APIs and paste interactions. User-initiated editing commands remain available. |
| Display capture | No public WKUIDelegate permission callback for screen sharing. Vein offers no display capture bridge or controls. |
| Motion and orientation | The public permission callback is unavailable on macOS. |

A capability without a public callback cannot be vetoed by this delegate.
Vein does not rely on injected JavaScript to enforce permissions. Check
engine-managed behavior on macOS 15 before treating unsupported access as
verified there.

## Verification

Run `make test`. The permission suite drives the real delegate, AppKit
sheets and disposable profile with simulated WebKit frames, capture states
and system authorization. It never opens a camera or microphone. Physical
device capture, system dialogs and the platform behavior of APIs without
callbacks require separate verification.
