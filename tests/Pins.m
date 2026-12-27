#import "TestApp.h"
#import "Private.h"
#import "Session.h"
#import "Tabs.h"
#import <unistd.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Pinned tab check failed on line %d\n", __LINE__); exit(1); \
} } while (0)
#define WAIT(condition) do { NSDate *end = [NSDate dateWithTimeIntervalSinceNow:8]; \
    while (!(condition)) { CHECK(end.timeIntervalSinceNow > 0); \
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; \
    } \
} while (0)

static VeinTabs *Tabs(VeinBrowser *browser) {
    return [browser featureOfClass:VeinTabs.class];
}

static WKWebView *Open(VeinBrowser *browser, NSString *path) {
    NSString *origin = NSProcessInfo.processInfo.environment[@"PIN_URL"];
    CHECK([origin hasPrefix:@"http://127.0.0.1:"]);
    NSURL *url = [NSURL URLWithString:[origin stringByAppendingString:path]];
    WKWebView *view = [Tabs(browser) openRequest:[NSURLRequest requestWithURL:url] background:NO];
    WAIT(!view.loading && [view.title isEqual:url.path]);
    return view;
}

static NSButton *Button(VeinTabs *tabs, WKWebView *view) {
    return (NSButton *)[tabs accessoriesForWebView:view].superview.subviews.firstObject;
}

static void Command(NSButton *button, NSString *title) {
    NSMenu *menu = button.menu;
    [menu update];
    NSInteger index = [menu indexOfItemWithTitle:title];
    CHECK(index >= 0 && [menu itemAtIndex:index].enabled && ![menu itemAtIndex:index].hidden);
    [menu performActionForItemAtIndex:index];
}

static void Shortcut(NSWindow *window, NSString *key, NSEventModifierFlags flags) {
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
        characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0];
    CHECK([NSApp.mainMenu performKeyEquivalent:event]);
}

static void Seed(VeinBrowser *browser) {
    CHECK([VeinSession setRestoreOnStartup:YES error:NULL]);
    NSWindow *window = browser.window;
    [window setContentSize:window.contentMinSize];
    VeinTabs *tabs = Tabs(browser);
    WKWebView *start = browser.webView;
    WAIT(!start.loading && [browser isStartPage:start.URL]);
    Command(Button(tabs, start), @"Pin Tab");
    WKWebView *regular = Open(browser, @"regular");
    WKWebView *moving = Open(browser, @"moving");
    WKWebView *first = Open(browser, @"first");
    NSButton *button = Button(tabs, first);
    [window.contentView layoutSubtreeIfNeeded];
    CHECK(NSWidth(button.superview.superview.visibleRect) < NSWidth(button.superview.superview.bounds));
    [browser focusAddress];
    NSText *editor = browser.addressField.currentEditor;
    [editor insertText:@"draft"];
    Shortcut(window, @"P", NSEventModifierFlagCommand | NSEventModifierFlagShift);
    CHECK(([tabs.webViews isEqual:@[start, first, regular, moving]]));
    CHECK(window.firstResponder == editor && [editor.string isEqual:@"draft"]);
    CHECK(button.accessibilitySelected && [button.accessibilityLabel containsString:@"Pinned"]);
    NSMenu *file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
    [file update];
    CHECK([file itemWithTitle:@"Close Pinned Tab"].enabled);
    NSMenu *list = [NSApp.windowsMenu itemWithTitle:@"Tabs"].submenu;
    [list update];
    CHECK([[list itemAtIndex:1].title containsString:@"Pinned, /first"]);
    CHECK(button.superview.subviews.lastObject.hidden);
    CHECK([button.accessibilityLabel containsString:@"/first"] &&
          [button.accessibilityLabel containsString:@"127.0.0.1"]);
    CHECK(!NSIsEmptyRect(button.visibleRect));
    Command(Button(tabs, moving), @"Pin Tab");
    CHECK(browser.webView == first && !Button(tabs, moving).accessibilitySelected);
    Command(button, @"Move Tab Right");
    CHECK(([tabs.webViews isEqual:@[start, moving, first, regular]]));
    [button.menu update];
    CHECK(![button.menu itemWithTitle:@"Move Tab Right"].enabled);
    [tabs moveWebView:first toIndex:3];
    [tabs moveWebView:regular toIndex:0];
    CHECK(([tabs.webViews isEqual:@[start, moving, first, regular]]));
    Command(button, @"Move Tab Left");
    Command(button, @"Unpin Tab");
    CHECK(!button.superview.subviews.lastObject.hidden);
    CHECK(![tabs isPinnedWebView:first] && ![button.accessibilityLabel containsString:@"Pinned"]);
    CHECK(([tabs.webViews isEqual:@[start, moving, first, regular]]));
    Shortcut(window, @"P", NSEventModifierFlagCommand | NSEventModifierFlagShift);
    CHECK([tabs isPinnedWebView:first] && window.firstResponder == editor);
    Shortcut(window, @"9", NSEventModifierFlagCommand);
    CHECK(browser.webView == regular);
    Shortcut(window, @"3", NSEventModifierFlagCommand);
    CHECK(browser.webView == first && button.accessibilitySelected && !NSIsEmptyRect(button.visibleRect));

    WKWebView *closed = Open(browser, @"closed");
    NSButton *closing = Button(tabs, closed);
    CHECK([window makeFirstResponder:closing.superview.subviews.lastObject]);
    Command(closing, @"Pin Tab");
    CHECK(window.firstResponder == closing);
    // The previous document remains visible during a provisional load.
    NSURLComponents *pending = [NSURLComponents componentsWithURL:closed.URL resolvingAgainstBaseURL:NO];
    pending.host = @"localhost";
    pending.path = @"/pending";
    [closed loadRequest:[NSURLRequest requestWithURL:pending.URL]];
    WAIT(closed.loading && [closing.accessibilityLabel containsString:@"Loading"]);
    CHECK([closing.accessibilityLabel containsString:@"127.0.0.1"] &&
          ![closing.accessibilityLabel containsString:@"localhost"]);
    [tabs selectWebView:first];
    Command(Button(tabs, closed), @"Close Pinned Tab");
    WAIT(![tabs.webViews containsObject:closed]);
    CHECK(browser.webView == first);

    VeinBrowser *other = [VeinBrowser openRegularWindow];
    WKWebView *last = Open(other, @"last");
    WKWebView *pinned = Open(other, @"other");
    [Tabs(other) setPinned:YES forWebView:pinned];
    NSButton *movedButton = Button(tabs, moving);
    CHECK([tabs moveWebView:moving toBrowser:other]);
    CHECK(([tabs.webViews isEqual:@[start, first, regular]]));
    CHECK(Tabs(other).webViews[0] == pinned && Tabs(other).webViews[1] == moving);
    CHECK(Tabs(other).webViews.lastObject == last && other.webView == moving);
    CHECK([Tabs(other) isPinnedWebView:moving] && Button(Tabs(other), moving) == movedButton);
    CHECK(movedButton.accessibilitySelected && [movedButton.accessibilityLabel containsString:@"Pinned"]);

    VeinBrowser *private = [VeinPrivate openWindow];
    WKWebView *secret = Open(private, @"private");
    Command(Button(Tabs(private), secret), @"Pin Tab");
    CHECK([Tabs(private) isPinnedWebView:secret]);
}

static NSButton *Choice(NSView *root, NSString *title) {
    if ([root isKindOfClass:NSButton.class] && [[(NSButton *)root title] isEqual:title]) return (id)root;
    for (NSView *child in root.subviews) {
        NSButton *result = Choice(child, title);
        if (result) return result;
    }
    return nil;
}

void VeinTest(VeinBrowser *browser) {
    NSString *phase = NSProcessInfo.processInfo.environment[@"PIN_PHASE"];
    if ([phase isEqual:@"seed"]) {
        Seed(browser);
    } else if ([phase isEqual:@"offline"]) {
        WKWebView *view = browser.webView;
        CHECK([Tabs(browser) isPinnedWebView:view]);
        WAIT(view.hidden && Choice(view.superview, @"Retry"));
        NSButton *button = Button(Tabs(browser), view);
        CHECK([button.title containsString:@"127.0.0.1"] &&
              [button.accessibilityLabel containsString:@"127.0.0.1"] &&
              [button.accessibilityLabel containsString:@"Pinned"]);
        CHECK([Tabs(browser) moveWebView:view toBrowser:nil]);
        VeinBrowser *destination = (id)view.window.windowController;
        CHECK(destination && destination != browser && [Tabs(destination) isPinnedWebView:view]);
        CHECK([Tabs(destination).webViews isEqual:@[view]]);
        Command(button, @"Unpin Tab");
        CHECK(![Tabs(destination) isPinnedWebView:view] && [button.title containsString:@"127.0.0.1"]);
    } else {
        if ([phase isEqual:@"restore"] || [phase isEqual:@"discard"]) {
            NSString *title = [phase isEqual:@"restore"] ? @"Restore Tabs" : @"Start Fresh";
            WAIT(Choice(browser.window.attachedSheet.contentView, title));
            [Choice(browser.window.attachedSheet.contentView, title) performClick:nil];
            WAIT(!browser.window.attachedSheet);
        }
        if ([phase isEqual:@"fresh"] || [phase isEqual:@"discard"]) {
            WAIT([browser isStartPage:browser.webView.URL]);
            CHECK(VeinBrowser.openBrowsers.count == 1 && Tabs(browser).webViews.count == 1);
            CHECK(![Tabs(browser) isPinnedWebView:browser.webView]);
        } else {
            WAIT(VeinBrowser.regularWindows.count == 2);
            for (VeinBrowser *owner in VeinBrowser.regularWindows) {
                VeinTabs *tabs = Tabs(owner);
                NSArray *views = tabs.webViews;
                CHECK(views.count == 2 || views.count == 3);
                CHECK([tabs isPinnedWebView:views[0]] && ![tabs isPinnedWebView:views.lastObject]);
                CHECK(owner.webView == views[views.count - 2] && [tabs isPinnedWebView:owner.webView]);
                NSString *path = views.count == 2 ? @"/first" : @"/moving";
                WAIT(!owner.webView.loading && [owner.webView.URL.path isEqual:path]);
                if (views.count == 3) {
                    NSButton *button = Button(tabs, views[0]);
                    CHECK(![[tabs titleForWebView:views[0]] containsString:@"Pinned"]);
                    CHECK([button.accessibilityLabel containsString:@"Pinned"] &&
                          [button.accessibilityLabel containsString:@"Not loaded"] &&
                          [button.accessibilityLabel containsString:@"127.0.0.1"]);
                    Command(button, @"Unpin Tab");
                    Command(button, @"Pin Tab");
                    [tabs moveWebView:views[0] toIndex:0];
                    CHECK(![views[0] URL] && owner.webView == views[1]);
                }
            }
            if (![phase isEqual:@"clear"]) {
                VeinTestMarkPassed();
                _exit(0);
            }
            VeinSession *session = [browser featureOfClass:VeinSession.class];
            CHECK([session clearRecoveryData:NULL]);
            [Tabs(browser) setPinned:NO forWebView:browser.webView];
            [Tabs(browser) setPinned:YES forWebView:browser.webView];
        }
    }
    VeinTestMarkPassed();
    [NSApp terminate:nil];
}
