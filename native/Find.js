// Body of callAsyncJavaScript, run only in Vein's isolated content world.
// A highlight leaves the page's selection, text and event handlers intact.
const cleanupKey = Symbol.for('vein.find.cleanup');
const stateKey = Symbol.for('vein.find.state');
if (!query.trim() || !document.body) {
    globalThis[cleanupKey]?.();
    return 0;
}

const SKIP_TAGS = new Set([
    'script', 'style', 'noscript', 'template',
    'iframe', 'canvas', 'video', 'audio', 'textarea', 'select'
]);
const OBSERVE_OPTS = {subtree: true, childList: true, characterData: true, attributes: true};

let state = globalThis[stateKey];
if (!state) {
    state = {
        name: null,
        sheet: null,
        observer: null,
        invalidate: null,
        dirty: true,
        runs: null,
        query: null,
        matches: null
    };
    state.invalidate = () => {
        if (state.dirty) return;
        state.dirty = true;
        state.runs = null;
        state.query = null;
        state.matches = null;
        state.observer?.disconnect();
    };
    state.observer = new MutationObserver(state.invalidate);
    const clear = () => {
        if (state.name) CSS.highlights.delete(state.name);
        if (state.sheet) {
            const sheets = document.adoptedStyleSheets;
            if (sheets.includes(state.sheet)) {
                document.adoptedStyleSheets = sheets.filter(s => s !== state.sheet);
            }
        }
        state.observer?.disconnect();
        removeEventListener('resize', state.invalidate);
        removeEventListener('pagehide', clear);
        state.runs = null;
        state.matches = null;
        delete globalThis[stateKey];
        delete globalThis[cleanupKey];
    };
    addEventListener('resize', state.invalidate);
    addEventListener('pagehide', clear);
    globalThis[stateKey] = state;
    globalThis[cleanupKey] = clear;
}

if (!state.dirty && state.observer.takeRecords().length) state.invalidate();

function buildRuns() {
    const body = document.body;
    const bodyStyle = getComputedStyle(body);
    if (bodyStyle.display === 'none' || bodyStyle.contentVisibility === 'hidden') return [];

    let bodyBlock = body;
    let d = bodyStyle.display;
    while (bodyBlock.parentElement && (d === 'inline' || d === 'contents')) {
        bodyBlock = bodyBlock.parentElement;
        d = getComputedStyle(bodyBlock).display;
    }

    const runs = [];
    let text = '';
    let parts = [];
    let activeBlock;
    function finishRun() {
        if (parts.length) {
            runs.push({text, parts, verified: false});
            text = '';
            parts = [];
        }
    }

    const blockStack = [bodyBlock];
    const visStack = [bodyStyle.visibility === 'visible'];
    let depth = 0;

    let node = body.firstChild;
    while (node) {
        if (node.nodeType === 1) {
            const tag = node.localName;
            if (tag === 'br') {
                finishRun();
            } else if (!SKIP_TAGS.has(tag) && node.firstChild) {
                const cs = getComputedStyle(node);
                const disp = cs.display;
                if (disp !== 'none' && cs.contentVisibility !== 'hidden') {
                    depth++;
                    blockStack[depth] = (disp === 'inline' || disp === 'contents')
                        ? blockStack[depth - 1]
                        : node;
                    visStack[depth] = cs.visibility === 'visible';
                    node = node.firstChild;
                    continue;
                }
            }
        } else if (node.nodeType === 3) {
            const len = node.length;
            if (len && visStack[depth]) {
                const curBlock = blockStack[depth];
                if (curBlock !== activeBlock) finishRun();
                activeBlock = curBlock;
                parts.push({node, start: text.length, end: text.length + len});
                text += node.data;
            }
        }

        while (node && !node.nextSibling) {
            node = node.parentNode;
            if (node === body) {
                node = null;
                break;
            }
            depth--;
        }
        if (node) node = node.nextSibling;
    }
    finishRun();
    return runs;
}

function verifyRun(run, probe) {
    let text = '';
    const parts = [];
    let parentRects;
    for (let i = 0; i < run.parts.length; i++) {
        const node = run.parts[i].node;
        const parent = node.parentElement;
        if (!parent) continue;
        const data = node.data;
        if (/^\s+$/.test(data)) {
            if (!parentRects) parentRects = new Map();
            let hasParentRect = parentRects.get(parent);
            if (hasParentRect === undefined) {
                hasParentRect = parent.getClientRects().length > 0;
                parentRects.set(parent, hasParentRect);
            }
            if (!hasParentRect) {
                probe.selectNodeContents(node);
                if (!probe.getClientRects().length) continue;
            }
        } else {
            probe.selectNodeContents(node);
            if (!probe.getClientRects().length) continue;
        }
        parts.push({node, start: text.length, end: text.length + data.length});
        text += data;
    }
    run.text = text;
    run.parts = parts;
    run.verified = true;
}

function findPart(parts, offset, strict) {
    let lo = 0;
    let hi = parts.length - 1;
    while (lo < hi) {
        const mid = (lo + hi) >>> 1;
        if (strict ? parts[mid].end > offset : parts[mid].end >= offset) hi = mid;
        else lo = mid + 1;
    }
    return parts[lo];
}

if (state.dirty) {
    state.runs = buildRuns();
    state.dirty = false;
    state.query = null;
    state.matches = null;
    if (document.documentElement) state.observer.observe(document.documentElement, OBSERVE_OPTS);
}

if (state.query !== query) {
    const literal = query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    // HTML commonly folds indentation and line breaks into a single space.
    const pattern = new RegExp(literal.replace(/\s+/g, '\\s+'), 'giu');
    const runs = state.runs;
    const matches = [];
    let probe;
    for (let i = 0; i < runs.length; i++) {
        const run = runs[i];
        if (!run.text) continue;
        pattern.lastIndex = 0;
        let hit = pattern.exec(run.text);
        if (!hit) continue;
        if (!run.verified) {
            if (!probe) probe = new Range();
            verifyRun(run, probe);
            if (!run.text) continue;
            pattern.lastIndex = 0;
            hit = pattern.exec(run.text);
            if (!hit) continue;
        }
        do {
            matches.push(i, hit.index, hit.index + hit[0].length);
        } while ((hit = pattern.exec(run.text)));
    }
    state.query = query;
    state.matches = matches;
}

const matches = state.matches;
const count = matches.length / 3;
if (!count || position === 0) {
    if (state.name) CSS.highlights.delete(state.name);
    return count;
}

const target = position < 0
    ? ((position % count) + count) % count + 1
    : ((position - 1) % count) + 1;
const base = (target - 1) * 3;
const run = state.runs[matches[base]];
const start = matches[base + 1];
const end = matches[base + 2];
const first = findPart(run.parts, start, true);
const last = findPart(run.parts, end, false);
const match = new Range();
match.setStart(first.node, start - first.start);
match.setEnd(last.node, end - last.start);

if (!state.sheet) {
    // The CSS registry is shared with the document. Use a fresh name to
    // avoid replacing any highlight the page itself may already have.
    state.name = 'vein-find-' + Math.random().toString(36).slice(2);
    state.sheet = new CSSStyleSheet();
    state.sheet.replaceSync('::highlight(' + state.name + ') { color: black; background-color: #ffda44; }');
}
if (!document.adoptedStyleSheets.includes(state.sheet)) {
    document.adoptedStyleSheets.push(state.sheet);
}
CSS.highlights.set(state.name, new Highlight(match));

if (!scrollToMatch) return count;

// Centre the range itself, from the innermost pane outwards. A long
// paragraph or pre can span a pane while its match is entirely hidden.
function reveal(scroller, x, y) {
    const rect = match.getClientRects()[0];
    if (!rect) return;
    scroller.scrollBy({left: rect.left + rect.width / 2 - x,
                       top: rect.top + rect.height / 2 - y, behavior: 'instant'});
}
for (let el = match.startContainer.parentElement; el && el !== document.scrollingElement;
     el = el.parentElement) {
    if (el.scrollWidth > el.clientWidth || el.scrollHeight > el.clientHeight) {
        const box = el.getBoundingClientRect();
        reveal(el, box.left + el.clientLeft + el.clientWidth / 2,
                   box.top + el.clientTop + el.clientHeight / 2);
    }
    if (getComputedStyle(el).position === 'fixed') return count;
}
reveal(window, innerWidth / 2, innerHeight / 2);
return count;
