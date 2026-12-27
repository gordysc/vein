#import "TestApp.h"
#import "Navigation.h"
#import "Tabs.h"
#import "Transfers.h"
#import "HistoryCursor.h"

#define Check(condition) do { \
    if (!(condition)) { fprintf(stderr, "Recovery check failed at line %d: %s\n", __LINE__, #condition); exit(1); } \
} while (0)

static NSView *Find(NSView *root, NSString *name) {
    if ([root.identifier isEqualToString:name]) return root;
    if ([root isKindOfClass:NSButton.class] && [[(NSButton *)root title] isEqualToString:name]) return root;
    if ([root isKindOfClass:NSTextField.class] && [[(NSTextField *)root stringValue] isEqualToString:name]) return root;
    for (NSView *child in root.subviews) {
        NSView *result = Find(child, name);
        if (result) return result;
    }
    return nil;
}

static NSView *Panel(WKWebView *view) {
    return Find(view.superview, @"VeinFailure");
}

static void Click(WKWebView *view, NSString *action) {
    NSButton *button = (NSButton *)Find(Panel(view), action);
    Check(button.enabled);
    [button performClick:nil];
}

static void Submit(VeinBrowser *browser, NSURL *url) {
    [browser focusAddress];
    NSTextView *editor = (NSTextView *)browser.addressField.currentEditor;
    Check(editor);
    [editor selectAll:nil];
    [editor insertText:url.absoluteString replacementRange:editor.selectedRange];
    [editor doCommandBySelector:@selector(insertNewline:)];
}

// Inject callbacks through the real delegate without changing system networking
// or terminating processes. Retry, Reload, Stop, Back and HTTP responses are real.
static void Fail(WKWebView *view, WKNavigation *navigation, NSURL *url, NSInteger code) {
    NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:@{
        NSURLErrorFailingURLErrorKey: url,
        NSLocalizedDescriptionKey: @"<b>untrusted page text</b>",
    }];
    [view.navigationDelegate webView:view didStartProvisionalNavigation:navigation];
    [view.navigationDelegate webView:view didFailProvisionalNavigation:navigation withError:error];
}

#define Wait(...) WaitAt(__LINE__, __VA_ARGS__)
static void WaitAt(int line, BOOL (^ready)(void)) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!ready()) {
        if (limit.timeIntervalSinceNow <= 0) {
            fprintf(stderr, "Recovery wait timed out at line %d\n", line);
            exit(1);
        }
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

// Evict the destination from WebKit's page cache so traversing to it
// contacts the server again and fails.
static WKBackForwardListItem *EvictedTarget(VeinBrowser *browser, NSURL *base, NSString *path) {
    WKWebView *view = browser.webView;
    NSURL *once = [base URLByAppendingPathComponent:path];
    Submit(browser, once);
    Wait(^BOOL{ return !view.loading && [view.URL isEqual:once]; });
    WKBackForwardListItem *target = view.backForwardList.currentItem;
    for (int i = 0; i < 8; i++) {
        NSURL *url = [base URLByAppendingPathComponent:[NSString stringWithFormat:@"evict%d", i]];
        Submit(browser, url);
        Wait(^BOOL{ return !view.loading && [view.URL isEqual:url]; });
    }
    return target;
}

static void CheckBackgroundCrash(VeinBrowser *browser, NSURL *base) {
    VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
    WKWebView *first = browser.webView;
    Wait(^BOOL{ return !first.loading; });
    WKWebView *second = [tabs openRequest:[NSURLRequest requestWithURL:base] background:YES];
    Wait(^BOOL{ return !second.loading && [second.title isEqual:@"First page"]; });
    [second.navigationDelegate webViewWebContentProcessDidTerminate:second];
    Check(browser.webView == first && !first.hidden && !Panel(first));
    [tabs selectWebView:second];
    NSView *retry = Find(Panel(second), @"Retry");
    Check(retry && browser.window.firstResponder == retry);
    [tabs selectWebView:first];
    Check(!first.hidden && !Panel(first));
    [tabs selectWebView:second];
    retry = Find(Panel(second), @"Retry");
    Check(retry && browser.window.firstResponder == retry);
    // A download opens the shelf without capturing the user's focus.
    VeinTransfers *transfers = [browser featureOfClass:VeinTransfers.class];
    [transfers showDownloads:nil];
    NSButton *hide = (NSButton *)Find(browser.bottomRows, @"Hide Downloads");
    Check(hide.enabled);
    [hide performClick:nil];
    Check(browser.window.firstResponder == retry);
    Click(second, @"Retry");
    Wait(^BOOL{ return !second.hidden && !second.loading && !Panel(second); });
    [tabs closeWebView:second];
    Wait(^BOOL{ return browser.webView == first; });
    Check(!first.hidden && !Panel(first));
}

@interface HistoryRequest : NSObject
@property NSURLRequest *request;
@end
@implementation HistoryRequest
- (WKNavigationType)navigationType { return WKNavigationTypeBackForward; }
@end

static void CheckRolledBackRetry(VeinBrowser *browser, NSURL *base) {
    WKWebView *view = browser.webView;
    NSURL *target = [base URLByAppendingPathComponent:@"earlier"];
    NSURL *retained = [base URLByAppendingPathComponent:@"later"];
    Submit(browser, target);
    Wait(^BOOL{ return !view.loading && [view.URL isEqual:target]; });
    WKBackForwardListItem *earlier = view.backForwardList.currentItem;
    WKNavigation *navigation = [view loadRequest:[NSURLRequest requestWithURL:retained]];
    Wait(^BOOL{ return !view.loading && [view.URL isEqual:retained]; });

    // Simulate WebKit selecting the destination during policy, then
    // rolling the cursor back before reporting the failure.
    HistoryRequest *action = [HistoryRequest new];
    action.request = [NSURLRequest requestWithURL:target];
    id<VeinNavigationObserver> errors = [browser featureOfClass:NSClassFromString(@"VeinErrors")];
    WithHistoryCursor(view.backForwardList, earlier, ^{
        [errors webView:view willAllowNavigationAction:(id)action];
    });
    Fail(view, navigation, target, NSURLErrorTimedOut);
    Check(Find(Panel(view), target.absoluteString));
    Click(view, @"Retry");
    Wait(^BOOL{ return !Panel(view) && !view.loading && [view.URL isEqual:target]; });
    Check([view.backForwardList.forwardItem.URL isEqual:retained]);

    // If the retained document pushes another route after a failed
    // Forward, the target entry disappears. Retry can still open its URL.
    action.request = [NSURLRequest requestWithURL:retained];
    WithHistoryCursor(view.backForwardList, view.backForwardList.forwardItem, ^{
        [errors webView:view willAllowNavigationAction:(id)action];
        id<VeinNavigationObserver> navigationObserver = [browser featureOfClass:VeinNavigation.class];
        [navigationObserver webView:view willAllowNavigationAction:(id)action];
        Fail(view, navigation, retained, NSURLErrorTimedOut);
        // Even if URL and the cursor agree on a failed same-origin entry,
        // the address still belongs to the document that stayed visible.
        WithReportedValue(view, @selector(URL), retained, ^{
            VeinNavigation *nav = [browser featureOfClass:VeinNavigation.class];
            [nav didShowWebView:view];
            Check([browser.addressField.stringValue isEqual:target.absoluteString]);
        });
    });
    [view evaluateJavaScript:@"history.pushState({}, '', '/new-route')" completionHandler:nil];
    Wait(^BOOL{ return [view.URL.path isEqual:@"/new-route"] && !view.canGoForward; });
    Wait(^BOOL{ return [browser.addressField.stringValue hasSuffix:@"/new-route"]; });
    Click(view, @"Retry");
    Wait(^BOOL{ return !Panel(view) && !view.loading && [view.URL isEqual:retained]; });
    Check([view.backForwardList.currentItem.URL isEqual:retained]);
    Check([view.backForwardList.backItem.URL.path isEqual:@"/new-route"]);
}

static void CheckIdentity(VeinBrowser *browser, NSURL *retained) {
    VeinTrust *trust = [browser featureOfClass:VeinTrust.class];
    Check([[trust committedURLForWebView:browser.webView] isEqual:retained]);
    NSTextField *identity = (NSTextField *)Find(browser.topRows, @"VeinOrigin");
    Check(identity && !identity.hidden);
    NSString *origin = [NSString stringWithFormat:@"http://%@:%@ ", retained.host, retained.port];
    Check([identity.stringValue hasPrefix:origin]);
    Wait(^BOOL{ return [browser.addressField.stringValue isEqual:retained.absoluteString]; });
    VeinNavigation *nav = [browser featureOfClass:VeinNavigation.class];
    Check([nav.visibleDocumentURL isEqual:retained]);
}

static void CheckNoContent(VeinBrowser *browser, NSURL *base, NSURL *other) {
    WKWebView *view = browser.webView;
    VeinTrust *trust = [browser featureOfClass:VeinTrust.class];
    VeinNavigation *navigation = [browser featureOfClass:VeinNavigation.class];
    WKBackForwardListItem *failed = EvictedTarget(browser, base, @"once-empty");
    NSURL *retained = view.URL;
    Check([view goToBackForwardListItem:failed]);
    Wait(^BOOL{ return Find(Panel(view), failed.URL.absoluteString) != nil; });
    NSURL *empty = [other URLByAppendingPathComponent:@"empty"];
    Check([view loadRequest:[NSURLRequest requestWithURL:empty]]);
    Wait(^BOOL{ return !view.hidden && !view.loading; });
    __block NSString *location;
    [view evaluateJavaScript:@"location.href" completionHandler:^(id result, NSError *error) {
        Check(!error);
        location = result;
    }];
    Wait(^BOOL{ return location != nil; });
    Check([location isEqual:retained.absoluteString]);
    CheckIdentity(browser, retained);

    // Force a stale native URL during a toolbar refresh even on systems
    // that restore WKWebView.URL after a 204.
    WithReportedValue(view, @selector(URL), empty, ^{
        [navigation didShowWebView:view];
        Check([browser.addressField.stringValue isEqual:retained.absoluteString]);
        Check([navigation.visibleDocumentURL isEqual:retained]);
        Check([[trust committedURLForWebView:view] isEqual:retained]);
    });
}

static void CheckHistory(VeinBrowser *browser, NSURL *base) {
    WKWebView *view = browser.webView;
    NSURL *drop = [base URLByAppendingPathComponent:@"drop"];
    Wait(^BOOL{ return !view.loading; });
    // A history traversal can fail before the pushed page finishes loading.
    // Back must recover the pushed route, not the page's initial entry.
    WKBackForwardListItem *target = EvictedTarget(browser, base, @"once-busy");
    Submit(browser, [base URLByAppendingPathComponent:@"push"]);
    Wait(^BOOL{ return view.loading && [browser.addressField.stringValue hasSuffix:@"/pushed"]; });
    NSURL *route = view.URL;
    Check([view goToBackForwardListItem:target]);
    Wait(^BOOL{ return Panel(view) != nil; });
    Click(view, @"Back");
    Wait(^BOOL{ return !Panel(view) && [view.URL isEqual:route] &&
                       [view.backForwardList.currentItem.URL isEqual:route]; });

    Submit(browser, [base URLByAppendingPathComponent:@"push"]);
    Wait(^BOOL{ return view.loading && [view.URL.path isEqual:@"/pushed"]; });
    [view evaluateJavaScript:@"fetch('/release-image')" completionHandler:nil];
    Wait(^BOOL{ return !view.loading; });
    WKBackForwardListItem *pushed = view.backForwardList.currentItem;
    Submit(browser, drop);
    Wait(^BOOL{ return Panel(view) != nil; });
    Click(view, @"Back");
    Check(!Panel(view) && view.backForwardList.currentItem == pushed);

    // Run script in the retained document, just as a timer can after a failure.
    Submit(browser, drop);
    Wait(^BOOL{ return Panel(view) != nil; });
    NSView *panel = Panel(view);
    for (NSString *method in @[@"replaceState", @"pushState"]) {
        NSString *script = [NSString stringWithFormat:@"history.%@({}, '', '#%@')", method, method];
        [view evaluateJavaScript:script completionHandler:nil];
        Wait(^BOOL{ return [view.URL.fragment isEqual:method]; });
        Check(view.hidden && Panel(view) == panel);
    }
    Click(view, @"Back");
    Check(!view.hidden && !Panel(view) && [view.URL.fragment isEqual:@"pushState"]);
}

static void CheckInterruptedHistory(VeinBrowser *browser, NSURL *base, NSURL *other, BOOL reload) {
    WKWebView *view = browser.webView;
    WKBackForwardListItem *once = EvictedTarget(browser, base, reload ? @"once-reload" : @"once-back");
    NSURL *anchor = [NSURL URLWithString:reload ? @"/anchor#original" : @"/anchor" relativeToURL:other].absoluteURL;
    Submit(browser, anchor);
    Wait(^BOOL{ return !view.loading && [view.URL isEqual:anchor]; });
    if (reload) {
        // Toolbar Reload refreshes the retained document even if the history
        // cursor still points to the failed destination.
        NSString *title = view.title;
        Check([view goToBackForwardListItem:once]);
        Wait(^BOOL{ return Panel(view) != nil; });
        VeinNavigation *nav = [browser featureOfClass:VeinNavigation.class];
        WithHistoryCursor(view.backForwardList, once, ^{
            [nav reload:nil];
            Wait(^BOOL{ return !view.loading && [view.URL isEqual:anchor] &&
                ![view.title isEqual:title] && view.title.length; });
            CheckIdentity(browser, anchor);
            [view evaluateJavaScript:@"history.replaceState({}, '', '#updated')" completionHandler:nil];
            Wait(^BOOL{ return [browser.addressField.stringValue hasSuffix:@"/anchor#updated"]; });
        });
        [view evaluateJavaScript:@"history.pushState({}, '', '#latest')" completionHandler:nil];
        Wait(^BOOL{ return [browser.addressField.stringValue hasSuffix:@"/anchor#latest"]; });
        NSURL *latest = view.URL;
        [view.navigationDelegate webViewWebContentProcessDidTerminate:view];
        Check(Find(Panel(view), latest.absoluteString));
        Click(view, @"Retry");
        Wait(^BOOL{ return !Panel(view) && !view.loading && [view.URL isEqual:latest]; });
        return;
    }
    [view evaluateJavaScript:@"document.querySelector('a').click()" completionHandler:nil];
    Wait(^BOOL{ return !view.loading && [view.URL.fragment isEqual:@"section"]; });
    NSURL *section = view.URL;
    Check([view goToBackForwardListItem:once]);
    Wait(^BOOL{ return Panel(view) != nil; });
    Click(view, @"Back");
    Wait(^BOOL{ return !Panel(view) && !view.hidden && [view.URL isEqual:section] &&
                       [view.backForwardList.currentItem.URL isEqual:section]; });
}

static void PushSameURL(WKWebView *view) {
    WKBackForwardListItem *before = view.backForwardList.currentItem;
    [view evaluateJavaScript:@"history.pushState({}, '')" completionHandler:nil];
    Wait(^BOOL{ return view.backForwardList.currentItem != before; });
    Check(Panel(view) && [view.URL isEqual:before.URL]);
}

static void CheckPartialLoads(VeinBrowser *browser, NSURL *base) {
    WKWebView *view = browser.webView;
    for (NSString *method in @[@"GET", @"POST"]) {
        BOOL get = [method isEqual:@"GET"];
        if (get) {
            Submit(browser, [base URLByAppendingPathComponent:@"partial"]);
        } else {
            Submit(browser, [base URLByAppendingPathComponent:@"form"]);
            Wait(^BOOL{ return !view.loading && [view.title isEqual:@"Form"]; });
            [view evaluateJavaScript:@"document.forms[0].action='/partial'; document.forms[0].submit()"
                   completionHandler:nil];
        }
        Wait(^BOOL{ return !view.loading && Panel(view); });
        [view evaluateJavaScript:@"history.pushState({}, '', '#later')" completionHandler:nil];
        Wait(^BOOL{ return [view.URL.fragment isEqual:@"later"]; });
        PushSameURL(view);
        Check(Panel(view) && !Find(Panel(view), get ? @"Back" : @"Retry"));
        Click(view, get ? @"Retry" : @"Back");
        Wait(^BOOL{ return !Panel(view) && !view.loading && [view.title isEqual:get ? @"Complete" : @"Form"]; });
    }
}

static void CheckRedirects(VeinBrowser *browser, NSURL *base) {
    WKWebView *view = browser.webView;
    for (NSString *status in @[@"303", @"307"]) {
        Submit(browser, [base URLByAppendingPathComponent:@"form"]);
        Wait(^BOOL{ return !view.loading && [view.title isEqual:@"Form"]; });
        NSString *script = [NSString stringWithFormat:
            @"document.forms[0].action='/%@'; document.forms[0].submit()", status];
        [view evaluateJavaScript:script completionHandler:nil];
        BOOL get = [status isEqual:@"303"];
        Wait(^BOOL{ return !view.loading && [view.title isEqual:get ? @"Redirected GET" : @"Retained POST"]; });
        if (!get) {
            Submit(browser, [base URLByAppendingPathComponent:@"drop"]);
            Wait(^BOOL{ return !view.loading && Panel(view); });
            PushSameURL(view);
            Click(view, @"Back");
            Check(!Panel(view) && !browser.window.attachedSheet && [view.title isEqual:@"Retained POST"]);
        }
        [view.navigationDelegate webViewWebContentProcessDidTerminate:view];
        Click(view, @"Retry");
        Wait(^BOOL{ return browser.window.attachedSheet || !Panel(view); });
        if (get) {
            Check(!browser.window.attachedSheet);
            Wait(^BOOL{ return !view.loading && [view.title isEqual:@"Redirected GET"]; });
        } else {
            NSButton *cancel = (NSButton *)Find(browser.window.attachedSheet.contentView, @"Cancel");
            Check(cancel.enabled);
            [cancel performClick:nil];
            Wait(^BOOL{ return !browser.window.attachedSheet; });
        }
    }
}

@interface PostRequest : NSObject
@property NSURLRequest *request;
@end
@implementation PostRequest
- (WKNavigationType)navigationType { return WKNavigationTypeFormSubmitted; }
@end

static void DrainQueue(void) {
    __block BOOL done = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ done = YES; });
    while (!done) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

static void CheckPanelReuseAndCoalescing(VeinBrowser *browser, NSURL *base) {
    VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
    id<VeinNavigationObserver> errors = [browser featureOfClass:NSClassFromString(@"VeinErrors")];
    WKWebView *orig = browser.webView;
    Wait(^BOOL{ return !orig.loading; });

    // Create 3 tabs with distinct failure configurations:
    // tabA: GET offline with live doc -> Back + Retry
    // tabB: POST timeout with live doc -> Back only
    // tabC: renderer crash -> Retry only
    WKWebView *tabA = [tabs openRequest:[NSURLRequest requestWithURL:base] background:YES];
    WKWebView *tabB = [tabs openRequest:[NSURLRequest requestWithURL:base] background:YES];
    WKWebView *tabC = [tabs openRequest:[NSURLRequest requestWithURL:base] background:YES];
    Wait(^BOOL{
        return !tabA.loading && [tabA.title isEqual:@"First page"] &&
               !tabB.loading && [tabB.title isEqual:@"First page"] &&
               !tabC.loading && [tabC.title isEqual:@"First page"];
    });

    NSURL *urlA = [base URLByAppendingPathComponent:@"offline-reuse"];
    NSURL *urlB = [base URLByAppendingPathComponent:@"post-reuse"];

    WKNavigation *navA = (id)[NSObject new];
    Fail(tabA, navA, urlA, NSURLErrorNotConnectedToInternet);

    PostRequest *post = [PostRequest new];
    NSMutableURLRequest *postReq = [NSMutableURLRequest requestWithURL:urlB];
    postReq.HTTPMethod = @"POST";
    post.request = postReq;
    [errors webView:tabB willAllowNavigationAction:(id)post];
    WKNavigation *navB = (id)[NSObject new];
    Fail(tabB, navB, urlB, NSURLErrorTimedOut);

    [tabC.navigationDelegate webViewWebContentProcessDidTerminate:tabC];

    // Switch across all 3 failed tabs and verify exact same panel instance is reused
    // with accurate heading, destination, buttons, and first responder.
    [tabs selectWebView:tabA];
    NSView *panelA = Panel(tabA);
    Check(panelA && tabA.hidden);
    Check(Find(panelA, @"You’re offline") && Find(panelA, urlA.absoluteString));
    Check(Find(panelA, @"Back") && Find(panelA, @"Retry"));
    Check(browser.window.firstResponder == Find(panelA, @"Retry"));

    [tabs selectWebView:tabB];
    NSView *panelB = Panel(tabB);
    Check(panelB == panelA && tabB.hidden);
    Check(Find(panelB, @"The request timed out") && Find(panelB, urlB.absoluteString));
    Check(Find(panelB, @"Back") && !Find(panelB, @"Retry"));
    Check(browser.window.firstResponder == Find(panelB, @"Back"));

    [tabs selectWebView:tabC];
    NSView *panelC = Panel(tabC);
    Check(panelC == panelA && tabC.hidden);
    Check(Find(panelC, @"The page stopped working") && Find(panelC, base.absoluteString));
    Check(!Find(panelC, @"Back") && Find(panelC, @"Retry"));
    Check(browser.window.firstResponder == Find(panelC, @"Retry"));

    // Switching to a healthy tab detaches the panel cleanly.
    [tabs selectWebView:orig];
    Check(!Panel(orig) && !orig.hidden);

    // KVO coalescing: 50 bursts on a live tab drain in a single pass,
    // and bursts on a dead (crashed) tab skip scheduling completely.
    Class errorsClass = NSClassFromString(@"VeinErrors");
    Method drainM = class_getInstanceMethod(errorsClass, @selector(drainDirtyViews));
    Check(drainM != NULL);
    __block NSUInteger drainCalls = 0;
    void (*origDrain)(id, SEL) = (void *)method_getImplementation(drainM);
    IMP repDrain = imp_implementationWithBlock(^(id self_) {
        if (self_ == errors) drainCalls++;
        origDrain(self_, @selector(drainDirtyViews));
    });
    method_setImplementation(drainM, repDrain);
    DrainQueue();
    drainCalls = 0;
    for (int i = 0; i < 25; i++) {
        [tabC willChangeValueForKey:@"URL"];
        [tabC didChangeValueForKey:@"URL"];
        [tabC willChangeValueForKey:@"loading"];
        [tabC didChangeValueForKey:@"loading"];
    }
    DrainQueue();
    Check(drainCalls == 0);
    for (int i = 0; i < 25; i++) {
        [tabA willChangeValueForKey:@"URL"];
        [tabA didChangeValueForKey:@"URL"];
        [tabA willChangeValueForKey:@"loading"];
        [tabA didChangeValueForKey:@"loading"];
    }
    DrainQueue();
    Check(drainCalls == 1);
    method_setImplementation(drainM, (IMP)origDrain);
    imp_removeBlock(repDrain);

    // Verify recovery works on the reused panel: Back on tabA, Retry on tabC.
    [tabs selectWebView:tabA];
    Check(Panel(tabA) == panelA);
    Click(tabA, @"Back");
    Check(!Panel(tabA) && !tabA.hidden && [tabA.title isEqual:@"First page"]);

    [tabs selectWebView:tabC];
    Check(Panel(tabC) == panelA);
    Click(tabC, @"Retry");
    Wait(^BOOL{ return !Panel(tabC) && !tabC.hidden && !tabC.loading && [tabC.title isEqual:@"First page"]; });

    [tabs closeWebView:tabA];
    [tabs closeWebView:tabB];
    [tabs closeWebView:tabC];
    [tabs selectWebView:orig];
    Wait(^BOOL{ return browser.webView == orig; });
}

void VeinTest(VeinBrowser *browser) {
    WKWebView *view = browser.webView;
    VeinNavigation *controls = [browser featureOfClass:NSClassFromString(@"VeinNavigation")];
    NSURL *base = [NSURL URLWithString:NSProcessInfo.processInfo.environment[@"VEIN_ERRORS_URL"]];
    NSURL *other = [NSURL URLWithString:NSProcessInfo.processInfo.environment[@"VEIN_ERRORS_OTHER"]];
    Check(controls && [base.host isEqual:@"127.0.0.1"] && [other.host isEqual:@"127.0.0.1"]);
    CheckPanelReuseAndCoalescing(browser, base);
    CheckBackgroundCrash(browser, base);
    CheckRolledBackRetry(browser, base);
    CheckNoContent(browser, base, other);
    CheckHistory(browser, base);
    CheckInterruptedHistory(browser, base, other, NO);
    CheckInterruptedHistory(browser, base, other, YES);
    CheckPartialLoads(browser, base);
    CheckRedirects(browser, base);
    NSURL *target = [NSURL URLWithString:@"recover?q=%3Cscript%3E&b=2" relativeToURL:base].absoluteURL;
    __block WKNavigation *first;
    __block WKBackForwardListItem *original;
    __block NSView *firstDrop;
    __block WKBackForwardListItem *h2, *h8;
    __block int page = 1;
    NSString *offline = NSProcessInfo.processInfo.environment[@"VEIN_ERRORS_OFFLINE"];
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *drop = [base URLByAppendingPathComponent:@"drop"];
    __block int step = 0;
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
        if (view.loading && step != 5) return;
        switch (step) {
        case 0:
            first = [view loadRequest:[NSURLRequest requestWithURL:base]];
            break;
        case 1: {
            if (![view.title isEqualToString:@"First page"]) return;
            original = view.backForwardList.currentItem;
            Check(original);
            Fail(view, first, target, NSURLErrorCancelled);
            Check(!Panel(view) && !view.hidden);
            Fail(view, first, target, NSURLErrorServerCertificateUntrusted);
            Check(!Panel(view) && !view.hidden);
            [browser focusAddress];
            NSTextView *editor = (NSTextView *)browser.addressField.currentEditor;
            [editor selectAll:nil];
            [editor insertText:@"still typing" replacementRange:editor.selectedRange];
            Fail(view, first, target, NSURLErrorCannotFindHost);
            Check(Find(Panel(view), @"Server not found"));
            Click(view, @"Back");
            Check(!Panel(view) && !view.hidden && view.backForwardList.currentItem == original);
            Check(browser.addressField.currentEditor == editor && [editor.string isEqual:@"still typing"]);
            [browser.window makeFirstResponder:view];
            Fail(view, first, target, NSURLErrorTimedOut);
            Check(Find(Panel(view), @"The request timed out"));
            Click(view, @"Back");
            // A failure must close Find without focusing the hidden page.
            [view.navigationDelegate webView:view didStartProvisionalNavigation:first];
            NSMenu *edit = [NSApp.mainMenu itemWithTitle:@"Edit"].submenu;
            [edit performActionForItemAtIndex:[edit indexOfItemWithTitle:@"Find…"]];
            NSButton *done = (NSButton *)Find(browser.topRows, @"Done");
            Check(done);
            NSError *timeout = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil];
            [view.navigationDelegate webView:view didFailProvisionalNavigation:first withError:timeout];
            Check(!done.window);
            Check(browser.window.firstResponder == Find(Panel(view), @"Retry"));
            [edit update];
            Check(![edit itemWithTitle:@"Find…"].enabled);
            Click(view, @"Back");
            Fail(view, first, target, NSURLErrorNotConnectedToInternet);
            Check(view.hidden && Find(Panel(view), @"You’re offline"));
            NSTextField *destination = (NSTextField *)Find(Panel(view), @"VeinFailureDestination");
            Check([destination.stringValue isEqualToString:target.absoluteString]);
            [browser.window.contentView layoutSubtreeIfNeeded];
            Check(Panel(view).frame.size.height > 0 && NSContainsRect(view.frame, Panel(view).frame));
            Check(!Find(Panel(view), @"<b>untrusted page text</b>"));
            Click(view, @"Retry");
            break;
        }
        case 2:
            if (![view.title isEqualToString:@"Recovered 1"] ||
                ![browser.addressField.stringValue isEqual:target.absoluteString]) return;
            Check(!Panel(view) && !view.hidden && [view.URL isEqual:target]);
            Check(view.backForwardList.backItem == original);
            [view.navigationDelegate webViewWebContentProcessDidTerminate:view];
            Check(view.hidden && Find(Panel(view), @"The page stopped working"));
            Check(Find(Panel(view), target.absoluteString));
            [browser focusAddress];
            Check(browser.addressField.currentEditor);
            [browser.window makeFirstResponder:nil];
            Click(view, @"Retry");
            break;
        case 3:
            if (![view.title isEqualToString:@"Recovered 2"]) return;
            Check(!Panel(view) && !view.hidden && controls.canGoBack);
            [controls goBack:nil];
            break;
        case 4:
            if (![view.title isEqualToString:@"First page"]) return;
            Check(!Panel(view) && [view.URL isEqual:base]);
            [view loadRequest:[NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"stall"]]];
            break;
        case 5: {
            if (!controls.canStop) return;
            // A late failure for an older request cannot replace the pending page.
            NSError *late = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut
                                            userInfo:@{NSURLErrorFailingURLErrorKey:base}];
            [view.navigationDelegate webView:view didFailProvisionalNavigation:first withError:late];
            Check(!Panel(view) && !view.hidden);
            [controls stop:nil];
            break;
        }
        case 6:
            Check(!Panel(view) && !view.hidden);
            [view loadRequest:[NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"unavailable"]]];
            break;
        case 7:
            if (![view.title isEqualToString:@"Server supplied this body"]) return;
            Check(!Panel(view) && !view.hidden);
            Submit(browser, drop);
            break;
        case 8: {
            if (!Panel(view)) return;
            Check(Find(Panel(view), drop.absoluteString));
            Check(!browser.addressField.currentEditor);
            firstDrop = Panel(view);
            __block BOOL hiddenOnRetry = NO;
            __block BOOL shownAgain = NO;
            Class errorsClass = NSClassFromString(@"VeinErrors");
            Method hideM = class_getInstanceMethod(errorsClass, @selector(willHideWebView:));
            Method showM = class_getInstanceMethod(errorsClass, @selector(didShowWebView:));
            void (*origHide)(id, SEL, WKWebView *) = (void *)method_getImplementation(hideM);
            void (*origShow)(id, SEL, WKWebView *) = (void *)method_getImplementation(showM);
            IMP repHide = imp_implementationWithBlock(^(id self_, WKWebView *w) {
                origHide(self_, @selector(willHideWebView:), w);
                if (w == view && !Panel(w)) hiddenOnRetry = YES;
            });
            IMP repShow = imp_implementationWithBlock(^(id self_, WKWebView *w) {
                origShow(self_, @selector(didShowWebView:), w);
                if (w == view && hiddenOnRetry && Panel(w)) shownAgain = YES;
            });
            method_setImplementation(hideM, repHide);
            method_setImplementation(showM, repShow);
            Click(view, @"Retry");
            Wait(^BOOL{ return shownAgain; });
            method_setImplementation(hideM, (IMP)origHide);
            method_setImplementation(showM, (IMP)origShow);
            imp_removeBlock(repHide);
            imp_removeBlock(repShow);
            Check(hiddenOnRetry && shownAgain && Panel(view) == firstDrop);
            Check(Find(Panel(view), drop.absoluteString));
            break;
        }
        case 9:
            if (!Panel(view)) return;
            Click(view, @"Back");
            Check(!Panel(view) && !view.hidden && [view.title isEqualToString:@"Server supplied this body"]);
            Submit(browser, [base URLByAppendingPathComponent:@"form"]);
            break;
        case 10:
            if (![view.title isEqual:@"Form"]) return;
            Check([browser.addressField.stringValue isEqual:view.URL.absoluteString]);
            [view evaluateJavaScript:@"document.forms[0].submit()" completionHandler:nil];
            break;
        case 11:
            if (!Panel(view)) return;
            Check(!Find(Panel(view), @"Retry"));
            Click(view, @"Back");
            Check([view.title isEqual:@"Form"]);
            [view evaluateJavaScript:@"history.pushState({}, '', '#two')" completionHandler:nil];
            break;
        case 12:
            if (![view.URL.fragment isEqual:@"two"]) return;
            Submit(browser, drop);
            break;
        case 13:
            if (!Panel(view)) return;
            [controls goBack:nil];
            break;
        case 14:
            if (view.URL.fragment || Panel(view)) return;
            Check(!view.hidden && !Panel(view));
            Submit(browser, [base URLByAppendingPathComponent:@"h1"]);
            break;
        case 15:
            if (![view.title isEqual:[NSString stringWithFormat:@"/h%d", page]]) return;
            if (page == 2) h2 = view.backForwardList.currentItem;
            if (page < 8) {
                page++;
                NSURL *origin = page == 8 ? other : base;
                Submit(browser, [origin URLByAppendingPathComponent:[NSString stringWithFormat:@"h%d", page]]);
                return;
            }
            h8 = view.backForwardList.currentItem;
            Check([files createFileAtPath:offline contents:nil attributes:nil]);
            [view goToBackForwardListItem:h2];
            break;
        case 16:
            if (!Panel(view)) return;
            // A second failure must not turn the failed history entry into
            // the displayed page. Both origins are offline during Back.
            Submit(browser, drop);
            break;
        case 17:
            if (!Find(Panel(view), drop.absoluteString)) return;
            Click(view, @"Back");
            break;
        case 18:
            if (Panel(view)) return;
            Check([view.title isEqual:@"/h8"]);
            Check([view.URL isEqual:h8.URL]);
            Check([view.backForwardList.currentItem.URL isEqual:h8.URL]);
            Check([browser.addressField.stringValue isEqual:h8.URL.absoluteString]);
            [view evaluateJavaScript:@"document.forms[0].submit()" completionHandler:nil];
            break;
        case 19:
            if (![view.title isEqual:@"Submitted"]) return;
            [view goToBackForwardListItem:h2];
            break;
        case 20: {
            if (!Panel(view)) return;
            // Force the stale cursor case even when WebKit has rolled
            // back. Returning to a POST entry must ask before replay.
            WithHistoryCursor(view.backForwardList, h2, ^{ Click(view, @"Back"); });
            break;
        }
        case 21:
        case 23: {
            NSWindow *sheet = browser.window.attachedSheet;
            if (!sheet) return;
            NSButton *cancel = (NSButton *)Find(sheet.contentView, @"Cancel");
            Check(cancel.enabled && Find(sheet.contentView, @"Resubmit"));
            [cancel performClick:nil];
            break;
        }
        case 22:
            if (browser.window.attachedSheet) return;
            [view.navigationDelegate webViewWebContentProcessDidTerminate:view];
            Check(Find(Panel(view), view.URL.absoluteString));
            Click(view, @"Retry");
            break;
        case 24:
            if (browser.window.attachedSheet) return;
            Submit(browser, drop);
            break;
        case 25:
            if (!Find(Panel(view), drop.absoluteString)) return;
            Check(!Find(Panel(view), @"Back"));
            [view goToBackForwardListItem:h2];
            break;
        case 26:
            if (!Panel(view)) return;
            if (!Find(Panel(view), h2.URL.absoluteString)) return;
            Check([files removeItemAtPath:offline error:nil]);
            Click(view, @"Retry");
            break;
        case 27:
            if (![view.title isEqual:@"/h2"]) return;
            Check([view.URL isEqual:h2.URL]);
            Check([view.backForwardList.currentItem.URL isEqual:h2.URL]);
            Check([[view.backForwardList.forwardList valueForKey:@"URL"] containsObject:h8.URL]);
            Check([browser.addressField.stringValue isEqual:view.URL.absoluteString]);
            Submit(browser, [base URLByAppendingPathComponent:@"silence.wav"]);
            break;
        case 28:
            if (![view.URL.path isEqual:@"/silence.wav"]) return;
            [timer invalidate];
            [view evaluateJavaScript:@"!!document.querySelector('audio,video')" completionHandler:^(id player, NSError *error) {
                Check(!error && [player boolValue] && !view.hidden && !Panel(view));
                VeinTestPass(browser);
            }];
            return;
        }
        fprintf(stderr, "Recovery step %d passed\n", step);
        step++;
    }];
}
