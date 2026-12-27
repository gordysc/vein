# Web media on macOS

Start playback with the page's controls. Use the speaker on a tab to mute
or unmute it without switching tabs. A crossed-out speaker stays available
even when playback pauses. Mute follows the tab across navigation. Closing
the tab stops its playback.

Use the site's full-screen control after interacting with the page. The
button at the top of the screen shows the top-level site's scheme, host
and port. Click it or press Escape to leave full screen. Navigation and
closing the tab also return you to the browser.

## Format and control limits

Vein uses the system WebKit decoders. The checked formats are PCM audio
in WAV and H.264 video in MP4. Other formats depend on the installed
macOS version. Vein ships no extra codecs or DRM support. A failed decode
leaves the page and its other controls available.

The speaker indicates an enabled, unmuted audio track playing at nonzero
volume. It cannot measure whether the samples are silent. It controls
HTML audio and video elements in the document and its frames, including
elements that start playing while the tab is muted. It leaves elements
that were already muted alone. Web Audio graphs, detached elements and
players in shadow trees are outside that control.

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
- The native exit button identified the loopback site and received hit
  tests. Escape, clicking the button, navigation and closing the playing
  tab restored the browser. The closed tab's audio paused.

The checks exercise a synthetic Escape key event and silent samples.
They do not verify speaker output, a physical keyboard or third-party sites.
