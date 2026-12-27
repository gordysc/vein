// A private WKContentWorld per frame. Report track state, never media URLs.
(() => {
    const channel = window.webkit.messageHandlers.veinMedia;
    const id = crypto.getRandomValues(new Uint32Array(4)).join("-");
    const players = new Set();
    const silenced = new WeakSet();
    let muted = false;
    let reported;
    let active = true;

    function update() {
        if (!active) return;
        let audible = false;
        for (const item of players) {
            if (!item.isConnected) {
                players.delete(item);
                continue;
            }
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

        // Leave a reply pending for the next mute change. Native script
        // evaluation can give a page a gesture even in an isolated world.
        const state = players.size ? audible : null;
        if (reported === state) return;
        reported = state;
        channel.postMessage([id, state, muted]).then(value => {
            if (!active || typeof value !== "boolean" || value === muted) return;
            muted = value;
            reported = undefined;
            update();
        });
    }

    // Named form fields can shadow even built-in DOM properties.
    const shadowRoot = Object.getOwnPropertyDescriptor(Element.prototype, "shadowRoot").get;
    function discover(element) {
        if (element instanceof HTMLMediaElement && !players.has(element)) {
            players.add(element);
            for (const name of ["play", "playing", "pause", "ended", "volumechange", "emptied", "error"])
                element.addEventListener(name, update);
            for (const name of ["change", "addtrack", "removetrack"])
                element.audioTracks.addEventListener(name, update);
        }
        const shadow = shadowRoot.call(element);
        if (shadow) watch(shadow);
    }

    function scan(root) {
        if (root instanceof Element) discover(root);
        const walker = Document.prototype.createTreeWalker.call(document, root, NodeFilter.SHOW_ELEMENT);
        for (let element = walker.nextNode(); element; element = walker.nextNode()) discover(element);
    }

    const observer = new MutationObserver(records => {
        for (const record of records) {
            for (const node of record.addedNodes) {
                if (node instanceof Element) scan(node);
            }
        }
        if (players.size) update();
    });
    function watch(root) {
        observer.observe(root, {childList: true, subtree: true});
        scan(root);
    }

    watch(document);
    window.addEventListener("pageshow", () => {
        active = true;
        watch(document);
        update();
    });
    window.addEventListener("pagehide", event => {
        if (!event.isTrusted) return;
        active = false;
        observer.disconnect();
        reported = undefined;
        channel.postMessage([id, null, muted]);
    });
})();
