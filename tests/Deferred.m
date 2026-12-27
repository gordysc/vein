#import "TestApp.h"
#import "Session.h"
#import "Tabs.h"
#import "Trust.h"
#import <unistd.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Deferred restore check failed on line %d\n", __LINE__); exit(1); \
} } while (0)
#define WAIT(condition) do { \
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:12]; \
    while (!(condition)) { \
        CHECK(end.timeIntervalSinceNow > 0); \
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]]; \
    } \
} while (0)

static VeinTabs *Tabs(VeinBrowser *browser) {
    return [browser featureOfClass:VeinTabs.class];
}

static BOOL Loaded(WKWebView *view, NSString *address) {
    return !view.loading && [view.title isEqual:@"Ready"] && [view.URL.absoluteString isEqual:address];
}

static id Find(NSView *root, Class cls, NSString *label) {
    if ([root isKindOfClass:cls] && [root.accessibilityLabel isEqual:label]) return root;
    for (NSView *child in root.subviews) {
        id result = Find(child, cls, label);
        if (result) return result;
    }
    return nil;
}

static void CheckWindow(VeinBrowser *browser, NSDictionary *window) {
    VeinTabs *tabs = Tabs(browser);
    VeinTrust *trust = [browser featureOfClass:VeinTrust.class];
    NSArray *views = tabs.webViews;
    NSArray *addresses = window[@"tabs"];
    CHECK(views.count == addresses.count);
    NSUInteger selected = [window[@"selected"] unsignedIntegerValue];
    CHECK(browser.webView == views[selected]);
    WAIT(Loaded(browser.webView, addresses[selected]));
    for (NSUInteger i = 0; i < views.count; ++i) {
        WKWebView *view = views[i];
        if (i == selected) {
            CHECK(![tabs deferredURLForWebView:view]);
            continue;
        }
        CHECK(!view.URL && !view.loading && ![trust committedURLForWebView:view]);
        NSURL *saved = [tabs deferredURLForWebView:view];
        CHECK([saved.absoluteString isEqual:addresses[i]]);
        NSButton *button = (id)[tabs accessoriesForWebView:view].superview.subviews.firstObject;
        CHECK([button.title containsString:saved.host] && [button.title containsString:@"Not loaded"]);
        CHECK([button.toolTip containsString:addresses[i]]);
        CHECK([button.accessibilityLabel containsString:addresses[i]]);
    }
}

static void UseForeground(VeinBrowser *front, VeinBrowser *other) {
    // The second window can't finish until a button in the first one works.
    WAIT([other.webView.title isEqual:@"Ready"] && other.webView.loading);
    CHECK(front.window.keyWindow && front.webView.window == front.window);
    __block BOOL clicked = NO;
    [front.webView evaluateJavaScript:@"document.querySelector('button').click()"
                    completionHandler:^(id result, NSError *error) {
        CHECK(!error);
        clicked = YES;
    }];
    WAIT(clicked);
}

static void EditLayout(VeinBrowser *front, VeinBrowser *other) {
    VeinTabs *tabs = Tabs(front);
    NSArray<WKWebView *> *views = tabs.webViews;
    NSString *results = [tabs deferredURLForWebView:views[0]].absoluteString;
    NSMenuItem *search = [NSApp.windowsMenu itemWithTitle:@"Search Tabs…"];
    CHECK(search && [NSApp sendAction:search.action to:search.target from:search]);
    WAIT(front.window.attachedSheet);
    NSWindow *sheet = front.window.attachedSheet;
    NSTextField *query = Find(sheet.contentView, NSTextField.class, @"Search tabs");
    WAIT(query.currentEditor);
    [query.currentEditor insertText:@"deferred%20sample"];
    NSTableView *table = Find(sheet.contentView, NSTableView.class, @"Open tabs");
    CHECK(table.numberOfRows == 1 && table.selectedRow == 0);
    CHECK(!views[0].loading && !views[0].URL);
    [sheet sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:sheet.windowNumber
        context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36]];
    WAIT(!front.window.attachedSheet && front.webView == views[0]);
    [tabs selectWebView:views[4]];
    [tabs selectWebView:views[0]];
    WAIT(Loaded(views[0], results));
    CHECK(![tabs deferredURLForWebView:views[0]] && !views[0].canGoBack);

    [tabs closeWebView:views[1]];
    WAIT(![tabs.webViews containsObject:views[1]]);
    NSString *base = NSProcessInfo.processInfo.environment[@"VEIN_FIXTURE_URL"];
    NSString *replacement = [base stringByAppendingString:@"replacement"];
    [views[2] loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:replacement]]];
    [tabs selectWebView:views[2]];
    WAIT(Loaded(views[2], replacement));
    CHECK(![tabs deferredURLForWebView:views[2]] && !views[2].canGoBack);
    [tabs selectWebView:views[0]];
    [tabs moveWebView:views[8] toIndex:0];
    CHECK(!views[8].URL && [tabs deferredURLForWebView:views[8]]);
    CHECK([tabs moveWebView:views[9] toBrowser:other]);
    WAIT(other.window.keyWindow && other.webView == views[9] &&
         Loaded(views[9], [base stringByAppendingString:@"9"]));
    CHECK(![Tabs(other) deferredURLForWebView:views[9]]);
}

void VeinTest(VeinBrowser *browser) {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *phase = env[@"DEFERRED_PHASE"];
    NSArray *windows = [NSJSONSerialization JSONObjectWithData:
        [env[@"DEFERRED_WINDOWS"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    if ([phase isEqual:@"fresh"]) {
        WAIT(!browser.webView.loading && [browser isStartPage:browser.webView.URL]);
        CHECK(VeinBrowser.regularWindows.count == 1 && Tabs(browser).webViews.count == 1);
        VeinTestPass(browser);
        return;
    }
    if ([phase isEqual:@"recover"]) {
        WAIT(browser.window.attachedSheet);
        CHECK(VeinBrowser.regularWindows.count == 1 && !browser.webView.URL);
        [browser.window endSheet:browser.window.attachedSheet returnCode:NSAlertSecondButtonReturn];
    }
    WAIT(VeinBrowser.regularWindows.count == windows.count && !browser.window.attachedSheet);
    NSArray<VeinBrowser *> *browsers = VeinBrowser.regularWindows;
    VeinBrowser *front = browsers.firstObject;
    WAIT(front.window.keyWindow);
    CheckWindow(front, windows.firstObject);
    if ([phase isEqual:@"clean"]) UseForeground(front, browsers[1]);
    for (NSUInteger i = 1; i < windows.count; ++i) CheckWindow(browsers[i], windows[i]);
    if ([phase isEqual:@"clean"]) {
        VeinTestMarkPassed();
        _exit(0); // Leave the interruption marker for the next launch.
    } else if ([phase isEqual:@"recover"]) {
        EditLayout(front, browsers[1]);
    } else if ([phase isEqual:@"clear"]) {
        VeinSession *session = [front featureOfClass:VeinSession.class];
        CHECK([session clearRecoveryData:NULL]);
        VeinTabs *tabs = Tabs(front);
        WKWebView *first = tabs.webViews.firstObject;
        [tabs moveWebView:first toIndex:1];
        CHECK([tabs deferredURLForWebView:first]);
        [tabs closeWebView:first];
        WAIT(![tabs.webViews containsObject:first]);
        CHECK(!session.canReopenClosedTab);
    } else {
        CHECK([phase isEqual:@"limit"]);
    }
    VeinTestMarkPassed();
    [NSApp terminate:nil];
}
