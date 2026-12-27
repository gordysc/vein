#import "TestApp.h"
#import "Private.h"
#import "Session.h"
#import "Tabs.h"
#import "Trust.h"
#import <objc/runtime.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Move tab check failed on line %d: %s\n", __LINE__, #condition); exit(1); \
} } while (0)
#define WAIT(condition) do { \
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:8]; \
    while (!(condition)) { \
        CHECK(end.timeIntervalSinceNow > 0); \
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; \
    } \
} while (0)

static VeinTabs *Tabs(VeinBrowser *browser) {
    return [browser featureOfClass:NSClassFromString(@"VeinTabs")];
}

static void Activate(VeinBrowser *browser) {
    [browser.window makeKeyAndOrderFront:nil];
    // A background test launch may not have a main window.
    if (!browser.window.mainWindow) {
        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification
                                                           object:browser.window];
    }
}

static NSURLRequest *Request(NSString *path) {
    NSString *root = NSProcessInfo.processInfo.environment[@"MOVE_URL"];
    CHECK([root hasPrefix:@"http://127.0.0.1:"]);
    return [NSURLRequest requestWithURL:[NSURL URLWithString:[root stringByAppendingString:path]]];
}

static id Evaluate(WKWebView *view, NSString *script) {
    __block id value;
    __block BOOL done = NO;
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        CHECK(!error);
        value = result;
        done = YES;
    }];
    WAIT(done);
    return value;
}

static NSMenu *TabMenu(VeinBrowser *browser, WKWebView *view) {
    NSView *tab = [Tabs(browser) accessoriesForWebView:view].superview;
    return tab.subviews.firstObject.menu;
}

static NSMenu *Destinations(NSMenu *menu) {
    NSMenu *list = [menu itemWithTitle:@"Move Tab to Window"].submenu;
    CHECK(list);
    [list.delegate menuNeedsUpdate:list];
    [list update];
    return list;
}

static NSString *MoveMarkerPath(NSString *name) {
    NSString *home = NSProcessInfo.processInfo.environment[@"VEIN_TEST_HOME"];
    return [home stringByAppendingPathComponent:name];
}

static id Control(NSView *view, NSString *identifier) {
    if ([view.identifier isEqual:identifier] ||
        ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:identifier])) return view;
    for (NSView *child in view.subviews) {
        id match = Control(child, identifier);
        if (match) return match;
    }
    return nil;
}

static void CheckRetry(VeinBrowser *browser) {
    VeinTabs *tabs = Tabs(browser);
    WKWebView *failed = [tabs openRequest:Request(@"retry") background:NO];
    WAIT(failed.hidden && Control(failed.superview, @"Retry"));
    CHECK([tabs moveWebView:failed toBrowser:nil]);
    VeinBrowser *target = (id)failed.window.windowController;
    NSButton *retry = Control(failed.superview, @"Retry");
    CHECK(target && target != browser && failed.hidden && retry.window == target.window);
    CHECK(!Control(browser.window.contentView, @"VeinFailure"));
    CHECK([NSFileManager.defaultManager createFileAtPath:MoveMarkerPath(@"retry") contents:nil attributes:nil]);
    [retry performClick:nil];
    WAIT(!failed.loading && !failed.hidden && [failed.title isEqual:@"/retry"]);
    [target.window close];
}

static void Edit(WKWebView *view) {
    [view.window makeFirstResponder:view];
    Evaluate(view, @"entry.focus()");
    [view.window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber context:nil
        characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7]];
    WAIT([Evaluate(view, @"entry.value") isEqual:@"x"]);
}

static void CheckPrompt(VeinBrowser *browser, WKWebView *view) {
    [Tabs(browser) closeWebView:view];
    WAIT(browser.window.attachedSheet);
    CHECK(browser.webView == view);
    CHECK(![Tabs(browser) moveWebView:view toBrowser:nil]);
    [browser.window endSheet:browser.window.attachedSheet returnCode:NSAlertFirstButtonReturn];
    WAIT(!browser.window.attachedSheet);
    CHECK([Evaluate(view, @"entry.value") isEqual:@"x"]);
    Evaluate(view, @"entry.form.reset()");
    WAIT([Evaluate(view, @"entry.value") isEqual:@""]);
}

static void CheckCapture(VeinBrowser *browser, NSMenuItem *command) {
    // Report a muted camera without asking for access to any device.
    Method getter = class_getInstanceMethod(WKWebView.class, @selector(cameraCaptureState));
    IMP saved = method_setImplementation(getter, imp_implementationWithBlock(
        ^WKMediaCaptureState(id receiver) { return WKMediaCaptureStateMuted; }));
    [command.menu update];
    CHECK(!command.enabled && ![Tabs(browser) moveWebView:browser.webView toBrowser:nil]);
    imp_removeBlock(method_setImplementation(getter, saved));
    [command.menu update];
    CHECK(command.enabled && VeinBrowser.regularWindows.count == 1);
}

static void CheckClosingDestination(VeinBrowser *source) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    __block VeinBrowser *closed = nil;
    id token = [center addObserverForName:@"VeinOpenBrowsersDidChange" object:nil queue:nil
                               usingBlock:^(NSNotification *note) {
        if (!closed && VeinBrowser.regularWindows.count == 2) {
            closed = VeinBrowser.regularWindows.firstObject;
            [closed.window close];
        }
    }];
    WKWebView *page = source.webView;
    CHECK(![Tabs(source) moveWebView:page toBrowser:nil]);
    [center removeObserver:token];
    CHECK(closed && !closed.webView && !closed.window.visible);
    CHECK([VeinBrowser.regularWindows isEqual:@[source]]);
    CHECK(source.webView == page && [Tabs(source).webViews isEqual:@[page]]);
}

// The source can become busy during destination registration, before
// detachment. Only a window still dedicated to this move should go away.
static void CheckInterruptedMove(VeinBrowser *source, BOOL reuse) {
    WKWebView *page = source.webView;
    NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 160, 80)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    __block VeinBrowser *opened = nil;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    id token = [center addObserverForName:@"VeinOpenBrowsersDidChange" object:nil queue:nil
                               usingBlock:^(NSNotification *note) {
        if (opened || VeinBrowser.regularWindows.count != 2) return;
        opened = VeinBrowser.regularWindows.firstObject;
        if (reuse) [Tabs(opened) openRequest:nil background:YES];
        [source.window beginSheet:sheet completionHandler:nil];
    }];
    CHECK(![Tabs(source) moveWebView:page toBrowser:nil]);
    [center removeObserver:token];
    CHECK(opened && source.window.attachedSheet == sheet);
    CHECK(source.webView == page && [Tabs(source).webViews isEqual:@[page]]);
    if (reuse) {
        CHECK(Tabs(opened).webViews.count == 2);
        [opened.window close];
    } else {
        CHECK(!opened.webView && !opened.window.visible);
    }
    CHECK([VeinBrowser.regularWindows isEqual:@[source]]);
    [source.window endSheet:sheet];
    WAIT(!source.window.attachedSheet);
    Activate(source);
}

static void CheckRestore(void) {
    WAIT(VeinBrowser.regularWindows.count == 2);
    VeinBrowser *target = VeinBrowser.regularWindows.firstObject;
    VeinBrowser *source = VeinBrowser.regularWindows.lastObject;
    WAIT([target.webView.title isEqual:@"/editor"] && !target.webView.loading);
    WAIT([source.webView.title isEqual:@"/source"] && !source.webView.loading);
    CHECK(Tabs(source).webViews.count == 1 && Tabs(target).webViews.count == 2);
    WKWebView *background = Tabs(target).webViews.firstObject;
    CHECK([Evaluate(target.webView, @"entry.value") isEqual:@""]);
    [Tabs(target) selectWebView:background];
    WAIT([background.title isEqual:@"/other"] && !background.loading);
}

static void CheckBackground(VeinBrowser *source, VeinBrowser *target) {
    VeinTabs *tabs = Tabs(source);
    WKWebView *first = source.webView;
    [first loadRequest:Request(@"source")];
    WAIT(!first.loading && [first.title isEqual:@"/source"]);
    // A popup and its opener can share the same script message controller.
    WKWebView *background = [tabs openWithConfiguration:first.configuration background:YES];
    [background loadRequest:Request(@"other")];
    WAIT([NSFileManager.defaultManager fileExistsAtPath:MoveMarkerPath(@"pending")]);
    CHECK(background.loading);
    VeinBrowser *private = [VeinPrivate openWindow];
    CHECK(![TabMenu(private, private.webView) itemWithTitle:@"Move Tab to Window"]);
    CHECK(![tabs moveWebView:background toBrowser:private]);
    CHECK(![Tabs(private) moveWebView:private.webView toBrowser:source]);
    VeinBrowser *closing = [VeinBrowser openRegularWindow];
    Activate(source);
    NSMenu *menu = TabMenu(source, background);
    NSMenu *list = Destinations(menu);
    CHECK(list.numberOfItems == 2);
    [closing.window close];
    [list performActionForItemAtIndex:0];
    CHECK(([tabs.webViews isEqual:@[first, background]]));
    CHECK(![tabs moveWebView:background toBrowser:closing]);
    [private.window close];
    NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 160, 80)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    [target.window beginSheet:sheet completionHandler:nil];
    WAIT(target.window.attachedSheet == sheet);
    CHECK(![tabs moveWebView:background toBrowser:target]);
    [target.window endSheet:sheet];
    WAIT(!target.window.attachedSheet);
    Activate(target);
    list = Destinations(menu);
    CHECK(list.numberOfItems == 1 && list.itemArray.firstObject.enabled);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    __block BOOL attempted = NO;
    id token = [center addObserverForName:@"VeinTabsDidChange" object:tabs queue:nil
                               usingBlock:^(NSNotification *note) {
        attempted = YES;
        [target.window close];
    }];
    [list performActionForItemAtIndex:0];
    [center removeObserver:token];
    CHECK(attempted && first == source.webView && [tabs.webViews isEqual:@[first]]);
    CHECK(target.webView == background && background.window == target.window);
    CHECK(target.window.firstResponder == background && Tabs(target).webViews.count == 2);
    CHECK(![(VeinSession *)[target featureOfClass:VeinSession.class] canReopenClosedTab]);
    CHECK(background.loading);
    Evaluate(first, @"fetch('/release'); void 0");
    WAIT(!background.loading && [background.title isEqual:@"/other"]);
    Edit(background);
    CheckPrompt(target, background);
    Activate(source);
    CHECK(![(VeinSession *)[source featureOfClass:VeinSession.class] canReopenClosedTab]);
    Edit(first);
    CheckPrompt(source, first);
}

void VeinTest(VeinBrowser *browser) {
    if ([NSProcessInfo.processInfo.environment[@"MOVE_PHASE"] isEqual:@"restore"]) {
        CheckRestore();
        VeinTestMarkPassed();
        [NSApp terminate:nil];
        return;
    }
    NSMenuItem *command = [NSApp.windowsMenu itemWithTitle:@"Move Tab to New Window"];
    CHECK(command);
    VeinTabs *tabs = Tabs(browser);
    WKWebView *editor = browser.webView;
    WAIT(!editor.loading);
    CheckCapture(browser, command);
    CheckInterruptedMove(browser, NO);
    CheckInterruptedMove(browser, YES);
    [editor loadRequest:Request(@"back")];
    WAIT(!editor.loading && [editor.title isEqual:@"/back"]);
    [editor loadRequest:Request(@"editor")];
    WAIT(!editor.loading && [editor.title isEqual:@"/editor"]);
    WKBackForwardListItem *back = editor.backForwardList.backItem;
    CHECK([back.URL.path isEqual:@"/back"]);
    Edit(editor);
    editor.pageZoom = 1.25;
    Evaluate(editor, @"scrollTo(0,800)");
    WAIT([Evaluate(editor, @"scrollY") intValue] == 800);
    CheckClosingDestination(browser);

    CHECK([NSApp.mainMenu performKeyEquivalent:[NSEvent keyEventWithType:NSEventTypeKeyDown
        location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagOption
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:browser.window.windowNumber
        context:nil characters:@"n" charactersIgnoringModifiers:@"n" isARepeat:NO keyCode:45]]);
    VeinBrowser *other = (id)editor.window.windowController;
    CHECK(other && other != browser && other.webView == editor);
    CHECK(Tabs(other).webViews.count == 1 && tabs.webViews.count == 1);
    WAIT([browser isStartPage:browser.webView.URL] && !browser.webView.loading);
    CHECK(other.window.firstResponder == editor);
    CHECK(editor.pageZoom == 1.25 && editor.backForwardList.backItem == back);
    CHECK([Evaluate(editor, @"entry.value") isEqual:@"x"]);
    CHECK([Evaluate(editor, @"scrollY") intValue] == 800);
    CHECK([other.addressField.stringValue isEqual:editor.URL.absoluteString]);
    CHECK(editor.navigationDelegate == [other featureOfClass:NSClassFromString(@"VeinTrust")]);
    CHECK(editor.UIDelegate == [other featureOfClass:NSClassFromString(@"VeinContexts")]);
    VeinTrust *trust = [other featureOfClass:VeinTrust.class];
    CHECK([[trust committedURLForWebView:editor] isEqual:editor.URL]);
    NSTextField *site = Control(other.topRows, @"VeinOrigin");
    CHECK(site && !site.hidden && [site.stringValue containsString:editor.URL.host]);
    CHECK([Control(browser.topRows, @"VeinOrigin") isHidden]);
    CHECK([[NSApp.windowsMenu itemWithTitle:@"Tabs"].submenu numberOfItems] == 1);
    CheckPrompt(other, editor);
    CheckBackground(browser, other);
    CHECK([Tabs(other) moveWebView:editor toBrowser:browser]);
    CHECK(browser.webView == editor && other.webView != editor);
    Activate(browser);
    [Destinations(NSApp.windowsMenu) performActionForItemAtIndex:0];
    CHECK(other.webView == editor && [browser.webView.title isEqual:@"/source"]);
    CheckRetry(browser);
    Activate(other);
    CHECK([VeinSession setRestoreOnStartup:YES error:NULL]);
    VeinTestMarkPassed();
    [NSApp terminate:nil];
}
