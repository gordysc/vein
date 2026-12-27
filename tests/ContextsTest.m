#import "TestApp.h"
#import "Tabs.h"
#import "HistoryCursor.h"
#import "Trust.h"
#import <objc/runtime.h>

// CI keeps the numeric line only. The assertion stays in the local log.
#define CHECK_AT(c, line) do { if (!(c)) { \
    fprintf(stderr, "Contexts check failed at line %d\nAssertion: %s\n", line, #c); exit(1); \
} } while (0)
#define CHECK(c) CHECK_AT(c, __LINE__)
#define WAIT_AT(c, line) do { NSDate *end = [NSDate dateWithTimeIntervalSinceNow:5]; while (!(c)) { \
    CHECK_AT(end.timeIntervalSinceNow > 0, line); \
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; \
} } while (0)
#define WAIT(c) WAIT_AT(c, __LINE__)

// Substitute only the app-launch boundary. Even if cancellation regresses,
// this test cannot invoke the user's mail client.
@interface TestWorkspace : NSObject
@property NSInteger opens;
@property NSURL *destination;
@end
@implementation TestWorkspace
- (NSURL *)URLForApplicationToOpenURL:(NSURL *)url { return [NSURL fileURLWithPath:@"/fake.app"]; }
- (BOOL)openURL:(NSURL *)url { self.opens++; self.destination = url; return YES; }
@end

// Wait for WebKit's policy callback before checking a rejected handoff.
@interface ContextObserver : NSObject <VeinFeature>
@property NSString *scheme;
@property WKNavigation *failed;
@end
@implementation ContextObserver
VEIN_FEATURE(ContextObserver)
- (instancetype)initWithBrowser:(VeinBrowser *)browser { return [super init]; }
- (void)requestExternalURL:(NSURL *)url fromFrame:(WKFrameInfo *)frame inWebView:(WKWebView *)view {
    self.scheme = url.scheme;
}
- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    self.failed = navigation;
}
@end

static void Click(WKWebView *view, NSInteger row) {
    CGFloat y = row * 50 + 25;
    NSPoint point = [view convertPoint:NSMakePoint(40, view.flipped ? y : NSHeight(view.bounds) - y) toView:nil];
    NSView *hit = [view hitTest:[view.superview convertPoint:point fromView:nil]];
    CHECK(hit);
    for (NSNumber *type in @[@(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp)]) {
        NSEvent *event = [NSEvent mouseEventWithType:type.integerValue location:point
            modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:view.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
        if (event.type == NSEventTypeLeftMouseDown) [hit mouseDown:event];
        else [hit mouseUp:event];
    }
}

static NSView *Find(NSView *view, NSString *label, BOOL button) {
    if (button && [view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:label]) return view;
    if (!button && [view isKindOfClass:NSTextField.class] && [[(NSTextField *)view stringValue] containsString:label]) return view;
    for (NSView *child in view.subviews) {
        NSView *match = Find(child, label, button);
        if (match) return match;
    }
    return nil;
}

#define Choose(window, label) ChooseAt(window, label, __LINE__)
static void ChooseAt(NSWindow *window, NSString *label, int line) {
    WAIT_AT(Find(window.attachedSheet.contentView, label, YES), line);
    NSWindow *sheet = window.attachedSheet;
    [(NSButton *)Find(sheet.contentView, label, YES) performClick:nil];
    WAIT_AT(window.attachedSheet != sheet, line);
}

static id Evaluate(WKWebView *view, NSString *script) {
    __block BOOL done = NO;
    __block id value;
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        CHECK(!error);
        value = result;
        done = YES;
    }];
    WAIT(done);
    return value;
}

static void Edit(WKWebView *view) {
    NSWindow *window = view.window;
    Click(view, 4);
    WAIT([Evaluate(view, @"document.activeElement.tagName") isEqual:@"INPUT"]);
    [window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
        characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7]];
    WAIT([Evaluate(view, @"document.querySelector('input').value") isEqual:@"x"]);
}

static void RetryLeave(WKWebView *view) {
    Evaluate(view, @"location='/empty'; setTimeout(()=>document.title='Retried',150); true");
    WAIT([view.title isEqual:@"Retried"]);
    CHECK(!view.window.attachedSheet);
}

static void CheckReloadLeave(VeinTabs *tabs, NSString *site) {
    NSURL *prior = [NSURL URLWithString:[site stringByAppendingString:@"/prior"]];
    NSURL *editor = [NSURL URLWithString:[site stringByAppendingString:@"/editor"]];
    WKWebView *view = [tabs openRequest:[NSURLRequest requestWithURL:prior] background:NO];
    WAIT(!view.loading && [view.URL isEqual:prior]);
    WKBackForwardListItem *item = view.backForwardList.currentItem;
    [view loadRequest:[NSURLRequest requestWithURL:editor]];
    WAIT(!view.loading && [view.URL isEqual:editor]);
    Evaluate(view, @"document.title='Before reload'");
    WAIT([view.title isEqual:@"Before reload"]);
    NSWindow *window = view.window;
    // A failed traversal can leave the cursor on another document even
    // after Reload commits. A fragment of that document still leaves us.
    WithHistoryCursor(view.backForwardList, item, ^{
        CHECK([view reload]);
        WAIT(!view.loading && [view.title isEqual:@"Ready"] && [view.URL isEqual:editor]);
        Edit(view);
        Evaluate(view, @"document.getElementById('leave').href='/prior#section'");
        Click(view, 5);
        WAIT(window.attachedSheet || (!view.loading && [view.URL.path isEqual:prior.path]));
        CHECK(Find(window.attachedSheet.contentView, @"Leave", YES));
        Choose(window, @"Cancel");
        CHECK([Evaluate(view, @"document.querySelector('input').value") isEqual:@"x"]);
    });
    [tabs closeWebView:view];
    Choose(window, @"Close Tab");
    WAIT(![tabs.webViews containsObject:view]);
}

// Quit bypasses NSWindowDelegate. Answer AppKit's nested event loop.
static void RequestQuit(NSWindow *window, BOOL approve) {
    __block BOOL answered = NO;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *sender) {
        if (!Find(window.attachedSheet.contentView, @"Quit Vein", YES)) return;
        [sender invalidate];
        answered = YES;
        if (approve) VeinTestMarkPassed();
        NSString *choice = approve ? @"Quit Vein" : @"Cancel";
        [(NSButton *)Find(window.attachedSheet.contentView, choice, YES) performClick:nil];
    }];
    [NSRunLoop.currentRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    [NSApp terminate:nil];
    WAIT(answered && !window.attachedSheet);
}

void VeinTest(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    WKWebView *view = browser.webView;
    NSWindow *window = browser.window;
    TestWorkspace *workspace = [TestWorkspace new];
    Method getter = class_getInstanceMethod(NSClassFromString(@"VeinContexts"), NSSelectorFromString(@"workspace"));
    CHECK(getter);
    method_setImplementation(getter, imp_implementationWithBlock(^id(id receiver) { return workspace; }));

    NSString *site = NSProcessInfo.processInfo.environment[@"VEIN_CONTEXT_URL"];
    CHECK([site hasPrefix:@"http://127.0.0.1:"]);
    NSURL *start = [NSURL URLWithString:[site stringByAppendingString:@"/start"]];
    WAIT(!view.loading && [browser isStartPage:view.URL]);
    CheckReloadLeave(tabs, site);
    [view loadRequest:[NSURLRequest requestWithURL:start]];
    WAIT(!view.loading && [view.title isEqual:@"Blocked"]);
    CHECK(tabs.webViews.count == 1);
    // A cross-origin iframe redirected to tel: during the initial load.
    ContextObserver *observer = [browser featureOfClass:ContextObserver.class];
    CHECK(!observer.scheme && !window.attachedSheet && !workspace.opens);

    Click(view, 0);
    WAIT(tabs.webViews.count == 2 && browser.webView != view);
    WKWebView *child = browser.webView;
    WAIT(!child.loading && [child.URL.path isEqual:@"/child"]);
    CHECK([Evaluate(child, @"opener === null") boolValue]);
    [tabs closeWebView:child];
    WAIT(browser.webView == view);

    WKWebView *sibling = [tabs openRequest:nil background:YES];
    Click(view, 1);
    WAIT([view.title isEqual:@"Signed in"] && tabs.webViews.count == 2);
    CHECK(browser.webView == view);
    [tabs closeWebView:sibling];

    Click(view, 9);
    WAIT([observer.scheme isEqual:@"tel"]);
    WAIT(!view.loading && [view.URL isEqual:start]);
    CHECK(!window.attachedSheet);

    Click(view, 2);
    WAIT(Find(window.attachedSheet.contentView, site, NO));
    CHECK(Find(window.attachedSheet.contentView, @"mailto", NO));
    CHECK(workspace.opens == 0);
    Choose(window, @"Cancel");
    CHECK(workspace.opens == 0);
    Click(view, 2);
    Choose(window, @"Open");
    WAIT(workspace.opens == 1);
    CHECK([workspace.destination.absoluteString isEqual:@"mailto:test@example.invalid"]);

    Click(view, 3);
    WAIT(Find(window.attachedSheet.contentView, @"First", NO));
    CHECK(Find(window.attachedSheet.contentView, @"Close Tab", YES));
    Choose(window, @"OK");
    WAIT([view.title isEqual:@"Done"]);
    CHECK(!window.attachedSheet);

    Click(view, 8);
    WAIT([observer.scheme isEqual:@"vein-unsupported"]);
    CHECK(!window.attachedSheet);
    Click(view, 6);
    WAIT(Find(window.attachedSheet.contentView, @"Continue?", NO));
    Choose(window, @"Cancel");
    WAIT([view.title isEqual:@"No"]);
    CHECK(workspace.opens == 1);
    Click(view, 7);
    WAIT(Find(window.attachedSheet.contentView, @"Sample", NO));
    Choose(window, @"OK");
    WAIT([view.title isEqual:@"Sample"]);

    Edit(view);
    // A different form posting to "#" replaces the document, even though
    // its URL looks like a same-page link.
    Click(view, 10);
    Choose(window, @"Cancel");
    Click(view, 5);
    Choose(window, @"Cancel");
    CHECK([view.URL isEqual:start]);
    RetryLeave(view);

    // Menu tracking and accessibility actions can bypass the window's
    // event monitor. Each explicit command should be able to ask again.
    NSMenu *menu = [NSApp.mainMenu itemWithTitle:@"View"].submenu;
    NSMenuItem *reload = [menu itemWithTitle:@"Reload Page"];
    CHECK(reload);
    for (int attempt = 0; attempt < 2; attempt++) {
        WAIT(!view.loading);
        [menu update];
        CHECK(reload.enabled);
        [menu performActionForItemAtIndex:[menu indexOfItem:reload]];
        Choose(window, @"Cancel");
        CHECK([Evaluate(view, @"document.querySelector('input').value") isEqual:@"x"]);
    }
    Evaluate(view, @"document.title='Retry'");
    RetryLeave(view);
    [tabs closeWebView:view];
    Choose(window, @"Cancel");
    CHECK(browser.webView == view);
    [window performClose:nil];
    Choose(window, @"Cancel");
    CHECK(window.visible);
    // A 204 leaves the edited document in place. A script cannot then
    // bring the sheet back by starting another navigation.
    Evaluate(view, @"document.getElementById('leave').href='/empty'; document.title='Retry'");
    Click(view, 5);
    Choose(window, @"Leave");
    WAIT(!view.loading);
    RetryLeave(view);
    WAIT([browser.addressField.stringValue isEqual:start.absoluteString]);
    CHECK([Evaluate(view, @"location.href") isEqual:start.absoluteString]);
    CHECK([Evaluate(view, @"document.querySelector('input').value") isEqual:@"x"]);
    VeinTrust *trust = [browser featureOfClass:VeinTrust.class];
    CHECK([[trust committedURLForWebView:view] isEqual:start]);

    // Navigate the edited opener while a different origin still has focus.
    Evaluate(view, @"window.hold=true;"
        "onmessage=()=>{document.title='Returning';location='/redirect'};true");
    Click(view, 1);
    WAIT([view.title isEqual:@"Returning"] && tabs.webViews.count == 2);
    CHECK(!window.attachedSheet && browser.webView != view);
    // The popup also has edits. Its own confirmation must detach before
    // the opener can show the deferred leave prompt.
    Edit(browser.webView);
    [tabs closeWebView:browser.webView];
    Choose(window, @"Close Tab");
    WAIT(browser.webView == view);
    Choose(window, @"Leave");
    WAIT(!view.loading && [view.URL.path isEqual:@"/next"]);
    CHECK(!window.attachedSheet);
    Edit(view);
    Evaluate(view, @"document.forms[0].requestSubmit()");
    WAIT(!view.loading && [view.URL.path isEqual:@"/saved"]);
    CHECK(!window.attachedSheet);
    Edit(view);
    Click(view, 3);
    Choose(window, @"Close Tab");
    WAIT(Find(window.attachedSheet.contentView, @"form", NO));
    Choose(window, @"Close Tab");
    WAIT(![tabs.webViews containsObject:view]);
    WKWebView *last = browser.webView;
    WAIT(!last.loading && [browser isStartPage:last.URL]);
    // A history destination with a fragment can be a different document.
    NSURL *anchor = [NSURL URLWithString:[site stringByAppendingString:@"/start#section"]];
    [last loadRequest:[NSURLRequest requestWithURL:anchor]];
    WAIT(!last.loading && [last.title isEqual:@"Blocked"]);
    NSString *busy = [site stringByAppendingString:@"/busy"];
    for (NSString *choice in @[@"Leave", @"Cancel"]) {
        // The image keeps the edited document loading. WebKit can advance
        // both URL and currentItem before asking about a cross-document Back.
        Evaluate(last, @"document.getElementById('leave').href='/busy'");
        Click(last, 5);
        WAIT(last.loading && [last.title isEqual:@"Ready"] && [browser.addressField.stringValue isEqual:busy]);
        CHECK([last.backForwardList.backItem.URL isEqual:anchor]);
        Edit(last);
        CHECK([last goBack]);
        WAIT(Find(window.attachedSheet.contentView, @"Leave", YES));
        CHECK([Evaluate(last, @"document.querySelector('input').value") isEqual:@"x"]);
        CHECK([browser.addressField.stringValue isEqual:busy]);
        Choose(window, choice);
        if ([choice isEqual:@"Leave"]) {
            WAIT(!last.loading && [last.URL isEqual:anchor] &&
                 [browser.addressField.stringValue isEqual:anchor.absoluteString]);
        }
    }
    WAIT([last.URL.absoluteString isEqual:busy] && [browser.addressField.stringValue isEqual:busy]);
    CHECK([Evaluate(last, @"document.querySelector('input').value") isEqual:@"x"]);
    Evaluate(last, @"document.getElementById('leave').href='/start#section'");
    Click(last, 5);
    Choose(window, @"Cancel");
    CHECK([Evaluate(last, @"document.querySelector('input').value") isEqual:@"x"]);
    Evaluate(last, @"history.pushState({}, '', '#stayed')");
    WAIT([browser.addressField.stringValue hasSuffix:@"#stayed"]);
    // Exercise window close and app-wide Quit independently. Keep a
    // second window open so accepting the first close doesn't end the app.
    VeinBrowser *second = [VeinBrowser new];
    [second showWindow:nil];
    VeinTabs *secondTabs = [second featureOfClass:VeinTabs.class];
    WKWebView *draft = [secondTabs openRequest:[NSURLRequest requestWithURL:
        [NSURL URLWithString:[site stringByAppendingString:@"/editor"]]] background:NO];
    WAIT(!draft.loading && [draft.title isEqual:@"Ready"]);
    Edit(draft);

    // A single decision covers edits in both windows. A competing Quit
    // must not bypass a pending close sheet on a different window.
    [window performClose:nil];
    WAIT(Find(window.attachedSheet.contentView, @"Close Window", YES));
    [second.window makeKeyAndOrderFront:nil];
    CHECK([NSApp.delegate applicationShouldTerminate:NSApp] == NSTerminateCancel);
    CHECK(!second.window.attachedSheet);
    Choose(window, @"Cancel");
    [second.window makeKeyAndOrderFront:nil];
    if (!second.window.mainWindow) {
        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification
                                                           object:second.window];
    }
    RequestQuit(second.window, NO);
    CHECK(window.visible && second.window.visible && !window.attachedSheet);
    CHECK([Evaluate(last, @"document.querySelector('input').value") isEqual:@"x"]);
    CHECK([Evaluate(draft, @"document.querySelector('input').value") isEqual:@"x"]);
    // External navigation opens one new tab even when both windows have
    // unsaved changes. Switching back must reveal the original live form.
    NSURL *incoming = [NSURL URLWithString:[site stringByAppendingString:@"/incoming"]];
    [NSApp.delegate application:NSApp openURLs:@[incoming]];
    CHECK(secondTabs.webViews.count == 3 && second.webView != draft && browser.webView == last);
    WAIT(!second.webView.loading && [second.webView.URL isEqual:incoming]);
    [secondTabs closeWebView:second.webView];
    WAIT(second.webView == draft);
    CHECK([Evaluate(draft, @"document.querySelector('input').value") isEqual:@"x"]);
    [secondTabs closeWebView:draft];
    Choose(second.window, @"Close Tab");
    WAIT(secondTabs.webViews.count == 1);
    [window performClose:nil];
    Choose(window, @"Close Window");
    WAIT(!window.visible);

    WKWebView *other = second.webView;
    WAIT(!other.loading && [second isStartPage:other.URL]);
    // Force a fresh request on Back. The fixture drops that connection,
    // leaving the old document visible and the history cursor unreliable.
    NSURL *history = [NSURL URLWithString:[site stringByAppendingString:@"/history"]];
    [other loadRequest:[NSURLRequest requestWithURL:history]];
    WAIT(!other.loading && [other.URL isEqual:history]);
    WKBackForwardListItem *item = other.backForwardList.currentItem;
    for (int i = 0; i < 12; i++) {
        NSURL *url = [NSURL URLWithString:[site stringByAppendingFormat:@"/page%d", i]];
        [other loadRequest:[NSURLRequest requestWithURL:url]];
        WAIT(!other.loading && [other.URL isEqual:url]);
    }
    ContextObserver *secondObserver = [second featureOfClass:ContextObserver.class];
    NSURL *retained = other.URL;
    Evaluate(other, @"window.retainedDocument = true");
    WKNavigation *interrupted = [other goToBackForwardListItem:item];
    CHECK(interrupted);
    WAIT(secondObserver.failed == interrupted);
    WAIT(!other.loading);
    CHECK([other.URL.path isEqual:@"/page11"]);
    CHECK(other.hidden);
    CHECK(Find(other.superview, @"Retry", YES));
    CHECK(Find(other.superview, history.absoluteString, NO));
    NSButton *back = (NSButton *)Find(other.superview, @"Back", YES);
    CHECK(back.enabled);
    [back performClick:nil];
    WAIT(!other.hidden);
    WAIT(!other.loading);
    WAIT([second.addressField.stringValue isEqual:retained.absoluteString]);
    VeinTrust *secondTrust = [second featureOfClass:VeinTrust.class];
    CHECK([[secondTrust committedURLForWebView:other] isEqual:retained]);
    CHECK([Evaluate(other, @"window.retainedDocument") boolValue]);
    CHECK([Evaluate(other, @"location.href") isEqual:retained.absoluteString]);
    Edit(other);
    Evaluate(other, @"document.getElementById('leave').href='/history#section'");
    // Make the link look like a fragment of the failed destination to
    // Vein, regardless of when this WebKit version restores its cursor.
    WithHistoryCursor(other.backForwardList, item, ^{
        Click(other, 5);
        WAIT(Find(second.window.attachedSheet.contentView, @"Leave", YES));
    });
    Choose(second.window, @"Cancel");
    CHECK([Evaluate(other, @"document.querySelector('input').value") isEqual:@"x"]);
    // Retry via an accessibility action dispatches no mouse or key event.
    // Ask again before leaving the unsaved edit after a failed request.
    [second prepareForNavigationCommand];
    CHECK([other loadRequest:[NSURLRequest requestWithURL:history]]);
    Choose(second.window, @"Leave");
    WAIT(other.hidden);
    WAIT(Find(other.superview, @"Retry", YES));
    [(NSButton *)Find(other.superview, @"Retry", YES) performClick:nil];
    Choose(second.window, @"Cancel");
    CHECK(!other.hidden);
    CHECK([Evaluate(other, @"window.retainedDocument") boolValue]);
    CHECK([Evaluate(other, @"document.querySelector('input').value") isEqual:@"x"]);
    RequestQuit(second.window, YES);
}
