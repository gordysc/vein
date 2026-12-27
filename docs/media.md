# Web media on macOS

Start playback with the page's controls. Use the speaker on a tab to mute
or unmute it without switching tabs. A crossed-out speaker stays available
even when playback pauses. Mute follows the tab across navigation. Closing
the tab stops its playback.

Use the site's full-screen control after interacting with the page. The
button at the top of the screen shows the top-level site's scheme, host
and port. Click it or press Escape to leave full screen. Switching tabs,
closing the tab and navigating to another document also return you to the
browser. Full screen ends when Vein asks whether to leave an edited form.
Updating a video's position in the URL keeps full screen open.

## Format and control limits

Vein uses the system WebKit decoders. The checked formats are PCM audio
in WAV and H.264 video in MP4. Other formats depend on the installed
macOS version. Vein ships no extra codecs or DRM support. A failed decode
leaves the page and its other controls available.

The speaker indicates an enabled, unmuted audio track playing at nonzero
volume. It cannot measure whether the samples are silent. It controls
HTML audio and video elements in the document, embedded frames and open
shadow trees discovered as the page loads or adds elements. It leaves
elements that were already muted alone. Web Audio graphs, detached
elements, closed shadow trees and shadow roots attached to existing
elements without a visible DOM change are outside that control.

## Desktop check

Run `make test` in a logged-in macOS desktop session. The media test
briefly enters full screen. It serves only loopback pages, generates silent
PCM samples and an alternating grey video with no audio track, and leaves
system audio settings untouched.

On macOS 27.3 on Apple silicon, the app test exercised the following
with AppKit events and the system WebKit engine.

- Playback and full screen without activation were rejected. A deliberately
  invalid audio source failed, and the same page still accepted clicks.
- Both samples advanced, paused and sought to two seconds. Muting the
  background tab left playback running. Unmuting preserved a page-muted
  element. A video without an audio track showed no speaker.
- An embedded frame on another loopback origin rewrote its document and
  played audio inside an open shadow tree. Muting and unmuting worked,
  and removing the frame cleared the speaker.
- The native exit button identified the site and passed AppKit hit testing.
  Escape, clicking the button, switching tabs, navigation and closing the
  playing tab restored the browser. The closed tab's audio paused.
- Navigating with an edited form returned to the browser before the
  confirmation was answered. Cancel kept the edited page open.
- Replacing the current history entry preserved full screen. A page could
  not reenter automatically after Escape. A bounded busy script held up
  the page, but the browser controls returned before the script finished.
  Another tab entered full screen with its own exit button while the first
  was busy. When the first page recovered, WebKit denied its automatic
  attempt to reenter. Closing a busy tab hid its presentation immediately.

The checks exercise a synthetic Escape key event and silent samples.
They do not verify speaker output, a physical keyboard or third-party sites.
