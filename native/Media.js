// A private WKContentWorld in each frame. The page can't invoke the native
// handler or replace these functions. Report track state, never media URLs.
(() => {
    const channel = window.webkit.messageHandlers.veinMedia;
    const id = crypto.getRandomValues(new Uint32Array(4)).join("-");
    const silenced = new WeakSet();
    let muted = false;
    let reported;

    function update() {
        let audible = false;
        for (const item of document.querySelectorAll("audio, video")) {
            // A removed element's final pause no longer reaches the window.
            item.addEventListener("pause", update);
            item.audioTracks.addEventListener("change", update);
            if (muted && !item.muted) {
                silenced.add(item);
                item.muted = true;
            } else if (!muted && silenced.delete(item)) {
                item.muted = false;
            }
            if (!item.paused && !item.ended && !item.error && !item.muted &&
                item.volume > 0 && item.readyState >= HTMLMediaElement.HAVE_CURRENT_DATA &&
                Array.from(item.audioTracks).some(track => track.enabled)) {
                audible = true;
            }
        }
        if (reported !== audible) {
            reported = audible;
            channel.postMessage([id, audible]).then(setMuted);
        }
    }

    function setMuted(value) {
        if (muted === value) return;
        muted = value;
        update();
    }
    globalThis.veinSetMuted = setMuted;
    for (const name of ["play", "playing", "pause", "ended", "volumechange", "emptied", "error"]) {
        window.addEventListener(name, event => {
            if (event.target instanceof HTMLMediaElement) update();
        }, true);
    }
    window.addEventListener("pageshow", update);
    window.addEventListener("pagehide", event => {
        if (!event.isTrusted) return;
        reported = undefined;
        channel.postMessage([id, null]);
    });
})();
