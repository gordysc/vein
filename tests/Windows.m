#import "TestApp.h"
#import "Private.h"
#import "Menus.h"
#import "Tabs.h"

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Windows assertion failed at line %d\n", __LINE__); exit(1); \
} } while (0)
#define WAIT(condition) do { NSDate *end = [NSDate dateWithTimeIntervalSinceNow:6]; \
    while (!(condition)) { CHECK(end.timeIntervalSinceNow > 0); \
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; \
    } \
} while (0)

static VeinTabs *Tabs(VeinBrowser *browser) {
    return [browser featureOfClass:VeinTabs.class];
}

static void Activate(VeinBrowser *browser) {
    [browser.window makeKeyAndOrderFront:nil];
    // A background test launch may not have a main window.
    if (!browser.window.mainWindow) {
        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification
                                                           object:browser.window];
    }
}

static void Shortcut(VeinBrowser *browser, NSString *key) {
    Activate(browser);
    CHECK([NSApp.mainMenu itemWithTitle:@"File"].submenu == VeinMenu(browser, @"File"));
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:browser.window.windowNumber context:nil characters:key charactersIgnoringModifiers:key
        isARepeat:NO keyCode:0];
    CHECK([NSApp.mainMenu performKeyEquivalent:event]);
}

static id Control(NSView *view, NSString *label) {
    if ([view.accessibilityLabel isEqual:label] ||
        ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:label])) return view;
    for (NSView *child in view.subviews) {
        id match = Control(child, label);
        if (match) return match;
    }
    return nil;
}

static void CheckSharedProfile(VeinBrowser *first, VeinBrowser *second) {
    CHECK(Control(second.trailingControls, @"Bookmark This Page…"));
    Shortcut(first, @"d");
    NSButton *save = Control(first.window.attachedSheet.contentView, @"Save");
    CHECK(save);
    [save performClick:nil];
    WAIT(!first.window.attachedSheet);
    CHECK(Control(second.trailingControls, @"Edit Bookmark…"));

    Shortcut(first, @",");
    NSPopUpButton *picker = Control(first.window.attachedSheet.contentView, @"Search provider");
    Shortcut(second, @",");
    NSPopUpButton *mirror = Control(second.window.attachedSheet.contentView, @"Search provider");
    CHECK(picker && mirror && picker != mirror);
    [picker selectItemAtIndex:[picker indexOfItemWithRepresentedObject:@"off"]];
    CHECK([picker sendAction:picker.action to:picker.target]);
    CHECK([mirror.selectedItem.representedObject isEqual:@"off"]);
    for (VeinBrowser *browser in @[first, second]) {
        [browser.window endSheet:browser.window.attachedSheet];
        WAIT(!browser.window.attachedSheet);
    }
}

static void CheckFind(NSArray<VeinBrowser *> *windows) {
    NSArray *queries = @[@"Local", @"page", @"private"];
    NSMutableArray *selected = [NSMutableArray array];
    for (VeinBrowser *browser in windows) {
        Shortcut(browser, @"f");
        NSTextField *field = Control(browser.topRows, @"Find on Page");
        NSTextView *editor = (id)field.currentEditor;
        CHECK(editor && editor == browser.window.firstResponder);
        [editor insertText:queries[selected.count] replacementRange:NSMakeRange(0, editor.string.length)];
        [selected addObject:browser.webView];
    }
    for (NSUInteger i = 0; i < windows.count; i++) {
        VeinBrowser *browser = windows[i];
        Activate(browser);
        NSTextField *field = Control(browser.topRows, @"Find on Page");
        CHECK(browser.webView == selected[i] && field.currentEditor == browser.window.firstResponder);
        CHECK([field.currentEditor.string isEqual:queries[i]]);
    }
}

void VeinTest(VeinBrowser *first) {
    NSString *base = NSProcessInfo.processInfo.environment[@"VEIN_FIXTURE_URL"];
    CHECK([base hasPrefix:@"http://127.0.0.1:"]);
    NSURL *url = [NSURL URLWithString:base];
    VeinBrowser *second = [VeinBrowser openRegularWindow];
    VeinBrowser *private = [VeinPrivate openWindow];
    CHECK(first.webView.configuration.websiteDataStore == second.webView.configuration.websiteDataStore);
    CHECK(!private.webView.configuration.websiteDataStore.persistent);
    WAIT(!private.webView.loading && [private isStartPage:private.webView.URL]);
    [private.webView evaluateJavaScript:@"document.title = 'Private fixture marker'" completionHandler:nil];
    WAIT([private.webView.title isEqual:@"Private fixture marker"]);
    Activate(first);
    CHECK([private.window.title hasPrefix:@"Private"] && ![private.window.title containsString:@"Private fixture marker"]);
    [NSApp.windowsMenu update];
    for (NSMenuItem *item in NSApp.windowsMenu.itemArray) {
        CHECK(![item.title containsString:@"Private fixture marker"]);
    }

    // Alternate the last regular window while a private one is in front.
    for (VeinBrowser *target in @[first, second]) {
        Activate(target);
        Activate(private);
        VeinBrowser *other = target == first ? second : first;
        CHECK(([VeinBrowser.openBrowsers isEqual:@[private, target, other]]));
        CHECK(([VeinBrowser.regularWindows isEqual:@[target, other]]));
        NSArray *untouched = Tabs(other).webViews;
        WKWebView *selected = other.webView;
        WKWebView *original = target.webView;
        [NSApp.delegate application:NSApp openURLs:@[url]];
        CHECK(Tabs(target).webViews.count == 2 && Tabs(target).webViews.firstObject == original);
        CHECK([Tabs(other).webViews isEqual:untouched] && other.webView == selected);
        CHECK(Tabs(private).webViews.count == 1);
        WAIT(!target.webView.loading && [target.webView.URL isEqual:url]);
    }
    CheckSharedProfile(first, second);
    Shortcut(private, @"t");
    WAIT(!private.webView.loading && [private isStartPage:private.webView.URL]);
    CHECK(Tabs(private).webViews.count == 2);
    CheckFind(@[first, second, private]);

    // Traverse only the second window's history. A tab switch there must
    // leave the selected documents and search fields elsewhere intact.
    WKWebView *page = first.webView;
    NSURL *anchor = [NSURL URLWithString:@"#two" relativeToURL:url].absoluteURL;
    [second.webView loadRequest:[NSURLRequest requestWithURL:anchor]];
    WAIT([second.webView.URL isEqual:anchor] && second.webView.canGoBack);
    Shortcut(second, @"[");
    WAIT([second.webView.URL isEqual:url] && second.webView.canGoForward);
    Shortcut(second, @"1");
    CHECK(second.webView == Tabs(second).webViews.firstObject);
    CHECK(first.webView == page && !page.canGoForward && [page.URL isEqual:url]);
    CHECK(Control(first.topRows, @"Find on Page") && Control(private.topRows, @"Find on Page"));
    [second.window performClose:nil];
    CHECK(!second.webView && [VeinBrowser.regularWindows isEqual:@[first]]);
    [private.window performClose:nil];
    CHECK([VeinBrowser.openBrowsers isEqual:@[first]]);
    VeinTestPass(first);
}
