#import "TestApp.h"
#import "Tabs.h"

#define Check(condition) do { if (!(condition)) { \
    fprintf(stderr, "Find test failed at line %d: %s\n", __LINE__, #condition); exit(1); \
} } while (0)

static BOOL WaitFor(BOOL (^ready)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!ready()) {
        if (end.timeIntervalSinceNow <= 0) return NO;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return YES;
}

static id Evaluate(WKWebView *view, NSString *script, WKContentWorld *world) {
    __block id value;
    [view evaluateJavaScript:script inFrame:nil inContentWorld:world completionHandler:^(id result, NSError *error) {
        Check(!error);
        value = result ?: NSNull.null;
    }];
    Check(WaitFor(^BOOL { return value != nil; }));
    return value;
}

static id Page(WKWebView *view, NSString *script) {
    return Evaluate(view, script, WKContentWorld.pageWorld);
}

// WebKit caches JS wrappers for the HighlightRegistry in each world.
static NSString *Highlight(WKWebView *view) {
    return Evaluate(view, @"[...CSS.highlights.values()].flatMap(h => [...h]).map(r => r.toString()).join('')",
                    [WKContentWorld worldWithName:@"org.gordysc.vein.find"]);
}

static NSTextField *Field(NSView *root, NSString *label) {
    if ([root isKindOfClass:NSTextField.class] && [root.accessibilityLabel isEqual:label])
        return (NSTextField *)root;
    for (NSView *child in root.subviews) {
        NSTextField *field = Field(child, label);
        if (field) return field;
    }
    return nil;
}

static void Key(NSWindow *window, NSString *character, unsigned short code, NSEventModifierFlags flags) {
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
        characters:character charactersIgnoringModifiers:character isARepeat:NO keyCode:code];
    if (flags & NSEventModifierFlagCommand) Check([NSApp.mainMenu performKeyEquivalent:event]);
    else [NSApp sendEvent:event];
}

static void Type(VeinBrowser *browser, NSString *text) {
    NSTextField *query = Field(browser.topRows, @"Find on Page");
    NSTextView *editor = (NSTextView *)query.currentEditor;
    Check(editor && editor == browser.window.firstResponder);
    [editor insertText:text replacementRange:NSMakeRange(0, editor.string.length)];
}

static void CheckMatch(VeinBrowser *browser, NSString *expected, NSString *text) {
    Check(WaitFor(^BOOL { return [Field(browser.topRows, @"Find results").stringValue isEqual:expected]; }));
    Check([Highlight(browser.webView) isEqual:text]);
}

static void CheckZoom(VeinBrowser *browser, int percent) {
    Check(lround(browser.webView.pageZoom * 100) == percent);
    NSString *title = [NSString stringWithFormat:@"%d%%", percent];
    for (NSView *view in browser.trailingControls.arrangedSubviews) {
        if ([view isKindOfClass:NSButton.class] && [((NSButton *)view).title isEqual:title]) return;
    }
    Check(NO);
}

void VeinTest(VeinBrowser *browser) {
    WKWebView *first = browser.webView;
    NSWindow *window = browser.window;
    NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    Check(WaitFor(^BOOL { return !first.loading && [browser isStartPage:first.URL]; }));
    NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 160, 80)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    [window beginSheet:sheet completionHandler:nil];
    Check(WaitFor(^BOOL { return window.attachedSheet == sheet; }));
    NSMenu *edit = [NSApp.mainMenu itemWithTitle:@"Edit"].submenu;
    NSMenu *viewMenu = [NSApp.mainMenu itemWithTitle:@"View"].submenu;
    [edit update];
    [viewMenu update];
    Check(![edit itemWithTitle:@"Find…"].enabled && ![viewMenu itemWithTitle:@"Zoom In"].enabled);
    [window endSheet:sheet];
    Check(WaitFor(^BOOL { return !window.attachedSheet; }));
    // A disposable document, including a page script that would break a
    // search run in the page world. No external site or shared pasteboard.
    Page(first, @"document.querySelectorAll('style').forEach(s => s.remove());"
                "document.body.innerHTML = '<p>Needle   nee<b>dle</b></p><p hidden>needle</p>"
                "<details><summary>Closed</summary><p>needle</p></details>"
                "<div style=\"content-visibility:hidden\"><p>needle</p></div>"
                "<p style=\"position:fixed;top:10px\">Pinned</p>"
                "<p style=\"margin-top:200vh\">NEEDLE</p><p>a.b axb</p>"
                "<div style=\"width:3em\"><a>alpha</a> <a>beta</a></div>"
                "<div id=\"pane\" style=\"width:180px;height:100px;overflow:auto\">"
                "<pre style=\"width:2000px;height:1600px\"></pre></div>';"
                "document.querySelector('pre').textContent = '\\n'.repeat(60) + ' '.repeat(160) + 'deep';"
                "window.RegExp = () => { throw Error('page world'); }; true");
    Key(window, @"f", 3, cmd);
    Type(browser, @"needle");
    CheckMatch(browser, @"1 of 3", @"Needle");
    Key(window, @"G", 5, cmd | NSEventModifierFlagShift);
    CheckMatch(browser, @"3 of 3", @"NEEDLE");
    Check([Page(first, @"scrollY > 0") boolValue]);
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"1 of 3", @"Needle");
    Key(window, @"\r", 36, 0);
    CheckMatch(browser, @"2 of 3", @"needle");
    Type(browser, @"needle needle");
    CheckMatch(browser, @"1 of 1", @"Needle   needle");
    Type(browser, @"alpha beta");
    CheckMatch(browser, @"1 of 1", @"alpha beta");
    Type(browser, @"deep");
    CheckMatch(browser, @"1 of 1", @"deep");
    Check([Page(first, @"const p = document.getElementById('pane').getBoundingClientRect();"
                       "const r = new Range(); r.selectNodeContents(document.querySelector('pre'));"
                       "const line = r.startContainer.firstChild; r.setStart(line, line.data.indexOf('deep'));"
                       "const b = r.getBoundingClientRect();"
                       "b.left >= p.left && b.right <= p.right && b.top >= p.top && b.bottom <= p.bottom"
                       " && p.top >= 0 && p.bottom <= innerHeight") boolValue]);
    Type(browser, @"' + [absent]");
    CheckMatch(browser, @"No matches", @"");
    Type(browser, @"   ");
    CheckMatch(browser, @"No matches", @"");
    NSNumber *before = Page(first, @"scrollY");
    Type(browser, @"Pinned");
    CheckMatch(browser, @"1 of 1", @"Pinned");
    Check([Page(first, @"scrollY") isEqual:before]);
    Type(browser, @"a.b");
    CheckMatch(browser, @"1 of 1", @"a.b");
    Type(browser, @"need");
    Type(browser, @"needle");
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"2 of 3", @"needle");
    Key(window, @"\e", 53, 0);
    Check(WaitFor(^BOOL { return !Field(browser.topRows, @"Find on Page"); }));
    Check(window.firstResponder == first);
    Check(!Highlight(first).length);

    CheckZoom(browser, 100);
    Key(window, @"=", 24, cmd);
    CheckZoom(browser, 110);
    for (int i = 0; i < 9; i++) Key(window, @"+", 24, cmd | NSEventModifierFlagShift);
    CheckZoom(browser, 200);
    [viewMenu update];
    Check(![viewMenu itemWithTitle:@"Zoom In"].enabled && [viewMenu itemWithTitle:@"Zoom Out"].enabled);

    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    Key(window, @"f", 3, cmd);
    Type(browser, @"needle");
    CheckMatch(browser, @"1 of 3", @"Needle");
    Type(browser, @"NEEDLE"); // Switch with an outstanding WebKit callback.
    WKWebView *second = [tabs openRequest:nil background:NO];
    Check(browser.webView == second);
    Check(WaitFor(^BOOL { return !Field(browser.topRows, @"Find on Page"); }));
    CheckZoom(browser, 100);
    for (int i = 0; i < 5; i++) Key(window, @"-", 27, cmd);
    CheckZoom(browser, 50);
    [viewMenu update];
    Check([viewMenu itemWithTitle:@"Zoom In"].enabled && ![viewMenu itemWithTitle:@"Zoom Out"].enabled);
    [tabs selectWebView:first];
    CheckZoom(browser, 200);
    Check(!Highlight(first).length);
    Key(window, @"0", 29, cmd);
    CheckZoom(browser, 100);
    [tabs selectWebView:second];
    CheckZoom(browser, 50);
    [tabs selectWebView:first];

    Key(window, @"f", 3, cmd);
    Check(!Field(browser.topRows, @"Find results").stringValue.length);
    Type(browser, @"needle");
    CheckMatch(browser, @"1 of 3", @"Needle");
    NSString *origin = NSProcessInfo.processInfo.environment[@"VEIN_TABS_URL"];
    Check([origin hasPrefix:@"http://127.0.0.1:"]);
    [first loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[origin stringByAppendingString:@"/first"]]]];
    Check(WaitFor(^BOOL { return !first.loading && [first.title isEqual:@"First"]; }));
    Check(WaitFor(^BOOL { return !Field(browser.topRows, @"Find on Page"); }));
    Check(window.firstResponder == first);
    Check(!Highlight(first).length);
    Page(first, @"const policy = document.createElement('meta');"
                "policy.httpEquiv = 'Content-Security-Policy'; policy.content = \"default-src 'none'\";"
                "document.head.append(policy); true");
    Key(window, @"f", 3, cmd);
    Type(browser, @"Next");
    CheckMatch(browser, @"1 of 1", @"Next");
    // Scroll tracking must not send the remaining keystrokes into the page.
    Page(first, @"const passage = document.createElement('p'); passage.textContent = 'Passage';"
                "passage.style.marginTop = '220vh'; document.body.append(passage);"
                "window.onscroll = () => { if (scrollY > 0) history.replaceState({}, '', '/passage'); }; true");
    Type(browser, @"Pass");
    Check(WaitFor(^BOOL { return [first.URL.path isEqual:@"/passage"]; }));
    CheckMatch(browser, @"1 of 1", @"Pass");
    NSTextField *field = Field(browser.topRows, @"Find on Page");
    Check([field.stringValue isEqual:@"Pass"] && field.currentEditor == window.firstResponder);
    [field.currentEditor insertText:@"age"];
    CheckMatch(browser, @"1 of 1", @"Passage");
    Page(first, @"window.onscroll = null; passage.textContent = 'New route';"
                "history.pushState({}, '', '/other'); true");
    CheckMatch(browser, @"No matches", @"");
    Check([field.stringValue isEqual:@"Passage"] && field.currentEditor == window.firstResponder);
    Page(first, @"passage.textContent = 'New route Passage PASSAGE'; true");
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"1 of 2", @"Passage");
    Type(browser, @"New route");
    CheckMatch(browser, @"1 of 1", @"New route");
    // Grow a results list after wrapping. A URL refresh should keep the
    // ordinal the user saw and leave their new scroll position alone.
    Page(first, @"passage.textContent = 'one ONE One'; true");
    Type(browser, @"one");
    CheckMatch(browser, @"1 of 3", @"one");
    Key(window, @"G", 5, cmd | NSEventModifierFlagShift);
    CheckMatch(browser, @"3 of 3", @"One");
    Page(first, @"scrollTo(0, 0); passage.append(' oNE'); history.replaceState({}, '', '/more'); true");
    CheckMatch(browser, @"3 of 4", @"One");
    Check([Page(first, @"scrollY === 0") boolValue]);
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"4 of 4", @"oNE");
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"1 of 4", @"one");
    Page(first, @"passage.append(' OnE'); history.replaceState({}, '', '/again'); true");
    CheckMatch(browser, @"1 of 5", @"one");
    // A scroll-tracking update during rapid Find Next must not leave the
    // second match highlighted below the viewport.
    Page(first, @"document.querySelector('a').textContent = 'Marker'; passage.textContent = 'MARKER';"
                "window.onscroll = () => { history.replaceState({}, '', '/tracking'); }; true");
    Type(browser, @"marker");
    Key(window, @"g", 5, cmd);
    Check(WaitFor(^BOOL { return [first.URL.path isEqual:@"/tracking"]; }));
    CheckMatch(browser, @"2 of 2", @"MARKER");
    Check([Page(first, @"passage.getBoundingClientRect().top >= 0 &&"
                       " passage.getBoundingClientRect().bottom <= innerHeight") boolValue]);
    [window makeFirstResponder:first];
    Key(window, @"\e", 53, 0);
    Check(WaitFor(^BOOL { return !Field(browser.topRows, @"Find on Page"); }));
    Check(!Highlight(first).length);

    // Regression tests on a clean page without the CSP meta tag above:
    // stylesheet reuse, cached repeat-Next, single-pass initial Find Previous,
    // hidden exclusion, and dynamic DOM invalidation.
    [first loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[origin stringByAppendingString:@"/second"]]]];
    Check(WaitFor(^BOOL { return !first.loading && [first.title isEqual:@"Second"]; }));
    WKContentWorld *findWorld = [WKContentWorld worldWithName:@"org.gordysc.vein.find"];
    Page(first, @"let html = '<p>foo<span style=\"display:none\">HIDDEN</span>bar</p>'"
                " + '<div style=\"visibility:hidden\">bad<span style=\"visibility:visible\">good</span></div>'"
                " + '<div style=\"display:inline\">Split </div><div style=\"display:inline\">inline</div>'"
                " + '<script>var ignored = \"scriptOnly\";</script>'"
                " + '<div id=\"dyn\"><p id=\"d1\">dyn</p><p id=\"d2\">DYN</p></div>';"
                "for (let i = 0; i < 200; i++) html += '<p>filler ' + i + (i % 50 === 0 ? ' repeat' : '') + '</p>';"
                "document.body.innerHTML = html; true");

    Key(window, @"f", 3, cmd);
    Type(browser, @"foobar");
    // Range.toString() spans across the display:none node between "foo" and "bar".
    CheckMatch(browser, @"1 of 1", @"fooHIDDENbar");
    // Capture the persistent highlight stylesheet and verify reuse across
    // queries and Find Next/Previous without recreating adoptedStyleSheets.
    Evaluate(first, @"globalThis.__savedSheet = document.adoptedStyleSheets[document.adoptedStyleSheets.length - 1];"
                    "globalThis.__origGCS = getComputedStyle.bind(window);"
                    "globalThis.__gcsCalls = 0;"
                    "globalThis.getComputedStyle = (...a) => { globalThis.__gcsCalls++; return globalThis.__origGCS(...a); }; true",
             findWorld);
    Type(browser, @"HIDDEN");
    CheckMatch(browser, @"No matches", @"");
    Type(browser, @"bad");
    CheckMatch(browser, @"No matches", @"");
    Type(browser, @"good");
    CheckMatch(browser, @"1 of 1", @"good");
    Type(browser, @"Split inline");
    CheckMatch(browser, @"1 of 1", @"Split inline");
    Type(browser, @"scriptOnly");
    CheckMatch(browser, @"No matches", @"");

    // Cached repeat-Next must reuse the stylesheet and skip re-walking all 200 paragraphs.
    Type(browser, @"repeat");
    CheckMatch(browser, @"1 of 4", @"repeat");
    Check([Evaluate(first, @"document.adoptedStyleSheets.length === 1 && document.adoptedStyleSheets[0] === globalThis.__savedSheet",
                    findWorld) boolValue]);
    Evaluate(first, @"globalThis.__gcsCalls = 0; true", findWorld);
    for (int i = 0; i < 5; i++) {
        Key(window, @"g", 5, cmd);
        NSString *expected = [NSString stringWithFormat:@"%d of 4", ((i + 1) % 4) + 1];
        CheckMatch(browser, expected, @"repeat");
    }
    NSNumber *repeatGcs = Evaluate(first, @"globalThis.__gcsCalls", findWorld);
    Check(repeatGcs.intValue < 50);
    Check([Evaluate(first, @"document.adoptedStyleSheets.length === 1 && document.adoptedStyleSheets[0] === globalThis.__savedSheet",
                    findWorld) boolValue]);

    // Dynamic DOM mutations mid-Find must invalidate the cache accurately.
    Type(browser, @"dyn");
    CheckMatch(browser, @"1 of 2", @"dyn");
    Page(first, @"const p = document.createElement('p'); p.id = 'd3'; p.textContent = 'Dyn';"
                "document.getElementById('dyn').append(p); true");
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"2 of 3", @"DYN");
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"3 of 3", @"Dyn");
    // Direct characterData edit invalidates cache.
    Page(first, @"document.getElementById('d2').firstChild.data = 'changed'; true");
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"2 of 2", @"Dyn");
    // CSS visibility toggle invalidates cache.
    Page(first, @"document.getElementById('d3').style.visibility = 'hidden'; true");
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"1 of 1", @"dyn");
    Page(first, @"document.getElementById('d3').style.visibility = 'visible'; true");
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"2 of 2", @"Dyn");
    // Node removal invalidates cache.
    Page(first, @"document.getElementById('d1').remove(); true");
    Key(window, @"g", 5, cmd);
    CheckMatch(browser, @"1 of 1", @"Dyn");

    // Initial Find Previous after a miss must jump directly to the last match in ONE pass.
    Type(browser, @"revmark");
    CheckMatch(browser, @"No matches", @"");
    Page(first, @"const box = document.createElement('div');"
                "box.innerHTML = '<p>revmark</p><p>REVMARK</p><p>RevMark</p>';"
                "document.body.append(box); true");
    Evaluate(first, @"globalThis.__hlLog = [];"
                    "const origSet = CSS.highlights.set.bind(CSS.highlights);"
                    "CSS.highlights.set = (k, h) => { globalThis.__hlLog.push([...h].map(r => r.toString()).join('')); return origSet(k, h); }; true",
             findWorld);
    Key(window, @"G", 5, cmd | NSEventModifierFlagShift);
    CheckMatch(browser, @"3 of 3", @"RevMark");
    Check([Evaluate(first, @"globalThis.__hlLog.length === 1 && globalThis.__hlLog[0] === 'RevMark'", findWorld) boolValue]);

    // Closing Find cleans up stylesheet, highlight, and cached state cleanly.
    Key(window, @"\e", 53, 0);
    Check(WaitFor(^BOOL { return !Field(browser.topRows, @"Find on Page"); }));
    Check(!Highlight(first).length);
    Check([Evaluate(first, @"document.adoptedStyleSheets.length === 0 && globalThis[Symbol.for('vein.find.state')] === undefined",
                    findWorld) boolValue]);
    VeinTestPass(browser);
}
