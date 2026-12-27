// Body of callAsyncJavaScript, run only in Vein's isolated content world.
// A highlight leaves the page's selection, text and event handlers intact.
const cleanup = Symbol.for('vein.find.cleanup');
globalThis[cleanup]?.();
if (!query.trim() || !document.body) return 0;

const literal = query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
// HTML commonly folds indentation and line breaks into a single space.
const pattern = new RegExp(literal.replace(/\s+/g, '\\s+'), 'giu');
let count = 0;
let match;

// Join inline runs so a passage can cross a link or emphasis boundary.
// Keep UTF-16 offsets into the actual text nodes for the selected range.
let text = '';
let parts = [];
function finishRun() {
    for (const hit of text.matchAll(pattern)) {
        if (++count !== position) continue;
        const end = hit.index + hit[0].length;
        const first = parts.find(p => p.end > hit.index);
        const last = parts.find(p => p.end >= end);
        match = new Range();
        match.setStart(first.node, hit.index - first.start);
        match.setEnd(last.node, end - last.start);
    }
    text = '';
    parts = [];
}

const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
const probe = new Range();
let block;
for (let node; (node = walker.nextNode()); ) {
    if (node.nodeType === Node.ELEMENT_NODE) {
        if (node.localName === 'br') finishRun();
        continue;
    }
    let parent = node.parentElement;
    if (getComputedStyle(parent).visibility !== 'visible') continue;
    probe.selectNodeContents(node);
    // A space between inline elements can have no box at a line wrap.
    if (!probe.getClientRects().length &&
        (!/^\s+$/.test(node.data) || !parent.getClientRects().length)) continue;
    while (parent.parentElement && ['inline', 'contents'].includes(getComputedStyle(parent).display))
        parent = parent.parentElement;
    if (parent !== block) finishRun();
    block = parent;
    parts.push({node, start: text.length, end: text.length + node.length});
    text += node.data;
}
finishRun();

if (match) {
    // The CSS registry is shared with the document. Use a fresh name to
    // avoid replacing any highlight the page itself may already have.
    const name = 'vein-find-' + Math.random().toString(36).slice(2);
    const sheet = new CSSStyleSheet();
    sheet.replaceSync('::highlight(' + name + ') { color: black; background-color: #ffda44; }');
    document.adoptedStyleSheets.push(sheet);
    CSS.highlights.set(name, new Highlight(match));
    globalThis[cleanup] = function clear() {
        CSS.highlights.delete(name);
        document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s => s !== sheet);
        removeEventListener('pagehide', clear);
        delete globalThis[cleanup];
    };
    addEventListener('pagehide', globalThis[cleanup]);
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
}
return count;
