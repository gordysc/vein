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
    else [window sendEvent:event];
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
    // A disposable document, including a page script that would break a
    // search run in the page world. No external site or shared pasteboard.
    Page(first, @"document.querySelectorAll('style').forEach(s => s.remove());"
                "document.body.innerHTML = '<p>Needle   nee<b>dle</b></p><p hidden>needle</p>"
                "<p style=\"margin-top:200vh\">NEEDLE</p><p>a.b axb</p>';"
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
    Type(browser, @"' + [absent]");
    CheckMatch(browser, @"No matches", @"");
    Type(browser, @"a.b");
    CheckMatch(browser, @"1 of 1", @"a.b");
    Key(window, @"\e", 53, 0);
    Check(!Field(browser.topRows, @"Find on Page"));
    Check(window.firstResponder == first || [(NSView *)window.firstResponder isDescendantOf:first]);
    Check(!Highlight(first).length);

    CheckZoom(browser, 100);
    Key(window, @"=", 24, cmd);
    CheckZoom(browser, 110);
    for (int i = 0; i < 9; i++) Key(window, @"+", 24, cmd | NSEventModifierFlagShift);
    CheckZoom(browser, 200);
    NSMenu *viewMenu = [NSApp.mainMenu itemWithTitle:@"View"].submenu;
    [viewMenu update];
    Check(![viewMenu itemWithTitle:@"Zoom In"].enabled && [viewMenu itemWithTitle:@"Zoom Out"].enabled);

    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    Key(window, @"f", 3, cmd);
    Type(browser, @"needle");
    CheckMatch(browser, @"1 of 3", @"Needle");
    Type(browser, @"NEEDLE"); // Switch with an outstanding WebKit callback.
    WKWebView *second = [tabs openRequest:nil background:NO];
    Check(browser.webView == second);
    Check(!Field(browser.topRows, @"Find on Page"));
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
    [browser loadStartPage:first];
    Check(WaitFor(^BOOL { return !first.loading && !Field(browser.topRows, @"Find on Page"); }));
    Check(!Highlight(first).length);
    VeinTestPass(browser);
}
