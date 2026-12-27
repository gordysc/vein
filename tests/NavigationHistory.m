#import "TestApp.h"
#import "Bookmarks.h"
#import "HistoryCursor.h"
#import "Navigation.h"
#import "Profile.h"
#import "Session.h"
#import "Tabs.h"

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "History check failed at line %d: %s\n", __LINE__, #condition); exit(1); \
} } while (0)

#define Wait(...) WaitAt(__LINE__, __VA_ARGS__)
static void WaitAt(int line, BOOL (^ready)(void)) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!ready()) {
        if (limit.timeIntervalSinceNow <= 0) {
            fprintf(stderr, "History wait timed out at line %d\n", line);
            exit(1);
        }
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

static BOOL Signal(NSString *name) {
    NSString *directory = NSProcessInfo.processInfo.environment[@"VEIN_NAV_SIGNALS"];
    return [NSFileManager.defaultManager fileExistsAtPath:[directory stringByAppendingPathComponent:name]];
}

static void Release(NSString *name) {
    NSString *directory = NSProcessInfo.processInfo.environment[@"VEIN_NAV_SIGNALS"];
    CHECK([NSFileManager.defaultManager createFileAtPath:[directory stringByAppendingPathComponent:name]
                                               contents:nil attributes:nil]);
}

static NSView *Find(NSView *root, NSString *name) {
    if ([root.identifier isEqual:name]) return root;
    if ([root isKindOfClass:NSButton.class] && [[(NSButton *)root title] isEqual:name]) return root;
    for (NSView *child in root.subviews) {
        NSView *found = Find(child, name);
        if (found) return found;
    }
    return nil;
}

static void CheckPage(VeinBrowser *browser, NSString *origin, NSString *url) {
    VeinNavigation *nav = [browser featureOfClass:VeinNavigation.class];
    NSTextField *site = (NSTextField *)Find(browser.topRows, @"VeinOrigin");
    CHECK(site && !site.hidden && [site.stringValue isEqual:[origin stringByAppendingString:@"  ·  Not secure"]]);
    CHECK([nav.visibleDocumentURL.absoluteString isEqual:url]);
    __block NSString *location;
    [browser.webView evaluateJavaScript:@"location.href" completionHandler:^(id value, NSError *error) {
        CHECK(!error);
        location = value;
    }];
    Wait(^BOOL{ return location != nil; });
    CHECK([location isEqual:url]);
    Wait(^BOOL{
        NSDictionary *snapshot = [VeinProfile objectForKey:@"session.snapshot" error:NULL];
        NSDictionary *record = snapshot[@"windows"] ? [snapshot[@"windows"] firstObject] : snapshot;
        NSArray *tabs = record[@"tabs"];
        NSUInteger selected = [record[@"selected"] unsignedIntegerValue];
        return selected < tabs.count && [tabs[selected] isEqual:url];
    });
}

static void CheckCopy(VeinBrowser *browser, NSString *expected) {
    [browser focusAddress];
    CHECK(browser.addressField.currentEditor && browser.window.firstResponder == browser.addressField.currentEditor);
    // Use the normal Copy command but keep it on a disposable pasteboard.
    NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
    Method general = class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard));
    IMP replacement = imp_implementationWithBlock(^NSPasteboard *(__unused id receiver) { return board; });
    IMP original = method_setImplementation(general, replacement);
    CHECK([browser.window.firstResponder tryToPerform:@selector(copy:) with:nil]);
    imp_removeBlock(method_setImplementation(general, original));
    CHECK([[board stringForType:NSPasteboardTypeString] isEqual:expected]);
    [board releaseGlobally];
    [browser.window makeFirstResponder:browser.webView];
}

static void Bookmark(VeinBrowser *browser, NSString *url) {
    VeinBookmarks *bookmarks = [browser featureOfClass:VeinBookmarks.class];
    [bookmarks bookmarkPage:nil];
    NSButton *save = (NSButton *)Find(browser.window.attachedSheet.contentView, @"Save");
    CHECK(save.enabled);
    [save performClick:nil];
    Wait(^BOOL{ return !browser.window.attachedSheet; });
    NSArray *rows = [VeinProfile objectForKey:@"bookmarks.items.v1" error:NULL];
    CHECK([[rows valueForKey:@"url"] containsObject:url]);
}

static void CheckOverlap(VeinBrowser *browser, NSString *base, NSString *other) {
    WKWebView *view = browser.webView;
    VeinNavigation *nav = [browser featureOfClass:VeinNavigation.class];
    NSString *page = [base stringByAppendingString:@"/page"];
    NSString *route = [base stringByAppendingString:@"/page#updated"];
    NSString *redirect = [base stringByAppendingString:@"/cross"];
    NSString *final = [other stringByAppendingString:@"/page-final"];
    CHECK([nav openURL:[NSURL URLWithString:page]]);
    Wait(^BOOL{ return !view.loading && [browser.addressField.stringValue isEqual:page]; });
    [view evaluateJavaScript:@"history.pushState({}, '', '/pushed'); history.replaceState({}, '', '/page#updated')"
           completionHandler:nil];
    Wait(^BOOL{ return [browser.addressField.stringValue isEqual:route]; });
    [nav goBack:nil];
    Wait(^BOOL{ return [browser.addressField.stringValue isEqual:page]; });
    CheckPage(browser, base, page);
    [nav goForward:nil];
    Wait(^BOOL{ return [browser.addressField.stringValue isEqual:route]; });
    CheckCopy(browser, route);

    // Replace a real, stalled POST with a redirect. Keep the final response
    // gated until the pending address and the retained document are checked.
    [view evaluateJavaScript:@"document.forms[0].submit()" completionHandler:nil];
    Wait(^BOOL{ return Signal(@"submit") && nav.canStop; });
    CHECK([nav openURL:[NSURL URLWithString:redirect]]);
    Wait(^BOOL{ return Signal(@"submit.closed") && Signal(@"redirected") && nav.canStop; });
    CHECK([browser.addressField.stringValue isEqual:redirect]);
    CheckCopy(browser, redirect);
    CheckPage(browser, base, route);
    Bookmark(browser, route);
    [browser focusAddress];
    [browser.addressField.currentEditor insertText:@"unfinished address"];
    Release(@"commit");
    Wait(^BOOL{ return !view.loading && [nav.visibleDocumentURL.absoluteString isEqual:final]; });
    CHECK([browser.addressField.currentEditor.string isEqual:@"unfinished address"]);
    CheckPage(browser, other, final);
    [browser.window makeFirstResponder:view];
    Wait(^BOOL{ return [browser.addressField.stringValue isEqual:final]; });
    CheckCopy(browser, final);
    [nav goBack:nil];
    Wait(^BOOL{ return !view.loading && [browser.addressField.stringValue isEqual:route]; });
    CheckPage(browser, base, route);
    [nav goForward:nil];
    Wait(^BOOL{ return !view.loading && [browser.addressField.stringValue isEqual:final]; });
    CheckPage(browser, other, final);
}

static void CheckCancellation(VeinBrowser *browser, NSString *base, NSString *other) {
    WKWebView *view = browser.webView;
    VeinNavigation *nav = [browser featureOfClass:VeinNavigation.class];
    VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
    // Switch tabs before WebKit delivers the cancellation and new start.
    NSString *second = [base stringByAppendingString:@"/p-second"];
    WKWebView *background = [tabs openRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:second]]
                                   background:YES];
    Wait(^BOOL{ return !background.loading && [background.URL.absoluteString isEqual:second]; });
    NSURL *slow = [NSURL URLWithString:[base stringByAppendingString:@"/stop"]];
    WKNavigation *first = [view loadRequest:[NSURLRequest requestWithURL:slow]];
    Wait(^BOOL{ return Signal(@"stop") && nav.canStop; });
    NSString *changed = [other stringByAppendingString:@"/page-late"];
    [view evaluateJavaScript:@"history.pushState({}, '', '/page-late')" completionHandler:nil];
    Wait(^BOOL{ return [view.backForwardList.currentItem.URL.absoluteString isEqual:changed]; });
    NSString *pending = [base stringByAppendingString:@"/cancel"];
    CHECK([nav openURL:[NSURL URLWithString:pending]]);
    [tabs selectWebView:background];
    Wait(^BOOL{ return Signal(@"stop.closed") && Signal(@"pending"); });
    // Deliver the old cancellation while the second request owns URL,
    // even on WebKit versions that sent it before the redirect.
    NSError *cancel = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled
                                      userInfo:@{NSURLErrorFailingURLErrorKey:slow}];
    WithReportedValue(view, @selector(URL), [NSURL URLWithString:pending], ^{
        [view.navigationDelegate webView:view didFailProvisionalNavigation:first withError:cancel];
    });
    CHECK(browser.webView == background && [browser.addressField.stringValue isEqual:second]);
    CheckPage(browser, base, second);
    [tabs selectWebView:view];
    CHECK(nav.canStop && [browser.addressField.stringValue isEqual:pending]);
    [nav stop:nil];
    Wait(^BOOL{ return Signal(@"pending.closed") && !view.loading &&
                       [browser.addressField.stringValue isEqual:changed]; });
    CHECK(!view.hidden && !browser.window.attachedSheet);
    CheckPage(browser, other, changed);
    Bookmark(browser, changed);
}

static void CheckReopenAndRetry(VeinBrowser *browser, NSString *base, NSString *other) {
    WKWebView *view = browser.webView;
    VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
    VeinNavigation *nav = [browser featureOfClass:VeinNavigation.class];
    NSString *changed = [other stringByAppendingString:@"/page-late"];
    VeinSession *session = [browser featureOfClass:VeinSession.class];
    [tabs closeWebViewWithoutConfirmation:view];
    CHECK(session.canReopenClosedTab);
    [session reopenClosedTab:nil];
    WKWebView *reopened = browser.webView;
    Wait(^BOOL{ return !reopened.loading && [browser.addressField.stringValue isEqual:changed]; });
    CheckPage(browser, other, changed);

    NSString *retry = [base stringByAppendingString:@"/page-retry"];
    CHECK([nav openURL:[NSURL URLWithString:retry]]);
    Wait(^BOOL{ return Signal(@"offline") && reopened.hidden && !reopened.loading &&
                       [browser.addressField.stringValue isEqual:changed]; });
    CheckPage(browser, other, changed);
    NSTextField *failed = (NSTextField *)Find(reopened.superview, @"VeinFailureDestination");
    CHECK([failed.stringValue isEqual:retry]);
    Release(@"online");
    [(NSButton *)Find(reopened.superview, @"Retry") performClick:nil];
    Wait(^BOOL{ return !reopened.hidden && !reopened.loading && [browser.addressField.stringValue isEqual:retry]; });
    CheckPage(browser, base, retry);

    // Simulate closing in the same turn as replaceState, before any
    // queued URL observer has had a chance to update the saved route.
    NSURL *latest = [NSURL URLWithString:[base stringByAppendingString:@"/page-latest"]];
    WithReportedValue(reopened.backForwardList.currentItem, @selector(URL), latest, ^{
        WithReportedValue(reopened, @selector(URL), latest, ^{
            [tabs closeWebViewWithoutConfirmation:reopened];
        });
    });
    CHECK(session.canReopenClosedTab);
    [session reopenClosedTab:nil];
    Wait(^BOOL{ return !browser.webView.loading && [browser.webView.URL isEqual:latest]; });
    CheckPage(browser, base, latest.absoluteString);
}

void VeinTest(VeinBrowser *browser) {
    WKWebView *view = browser.webView;
    VeinNavigation *nav = [browser featureOfClass:VeinNavigation.class];
    NSString *base = NSProcessInfo.processInfo.environment[@"VEIN_NAV_URL"];
    NSString *other = NSProcessInfo.processInfo.environment[@"VEIN_NAV_OTHER"];
    CHECK([base hasPrefix:@"http://127.0.0.1:"] && [other hasPrefix:@"http://127.0.0.1:"]);
    Wait(^BOOL{ return !view.loading; });
    [browser.window makeFirstResponder:view];

    WKBackForwardListItem *(^visit)(NSString *, NSString *) = ^(NSString *origin, NSString *path) {
        NSString *url = [origin stringByAppendingString:path];
        CHECK([nav openURL:[NSURL URLWithString:url]]);
        Wait(^BOOL{ return !view.loading && [view.URL.absoluteString isEqual:url]; });
        return view.backForwardList.currentItem;
    };

    WKBackForwardListItem *prior = visit(other, @"/prior");
    for (int i = 0; i < 12; i++) visit(base, [NSString stringWithFormat:@"/p%d", i]);

    // The document can change its URL while waiting on an image.
    CHECK([nav openURL:[NSURL URLWithString:[base stringByAppendingString:@"/busy"]]]);
    Wait(^BOOL{ return Signal(@"image") && [browser.addressField.stringValue hasSuffix:@"/busy"]; });
    CHECK([nav openURL:[NSURL URLWithString:[base stringByAppendingString:@"/busy#one"]]]);
    Wait(^BOOL{ return [view.URL.fragment isEqual:@"one"] && [browser.addressField.stringValue hasSuffix:@"/busy#one"]; });
    [view evaluateJavaScript:@"location.hash = 'two'" completionHandler:nil];
    Wait(^BOOL{ return [browser.addressField.stringValue hasSuffix:@"/busy#two"]; });

    // Reload with two fragment entries already in history. Back must
    // still follow the hash even while the reloaded image is pending.
    [nav stop:nil];
    Wait(^BOOL{ return Signal(@"image.closed") && !view.loading; });
    NSString *dir = NSProcessInfo.processInfo.environment[@"VEIN_NAV_SIGNALS"];
    CHECK([NSFileManager.defaultManager removeItemAtPath:[dir stringByAppendingPathComponent:@"image"] error:NULL]);
    [nav reload:nil];
    Wait(^BOOL{ return Signal(@"image") && nav.canStop; });
    [nav goBack:nil];
    Wait(^BOOL{ return [browser.addressField.stringValue hasSuffix:@"/busy#one"]; });

    [view evaluateJavaScript:@"history.pushState({}, '', '/pushed')" completionHandler:nil];
    Wait(^BOOL{ return [browser.addressField.stringValue hasSuffix:@"/pushed"]; });
    [view evaluateJavaScript:@"location.hash = 'h'" completionHandler:nil];
    Wait(^BOOL{ return [browser.addressField.stringValue hasSuffix:@"/pushed#h"]; });
    CHECK(nav.canStop && !nav.canGoForward);
    [nav goBack:nil];
    Wait(^BOOL{ return [browser.addressField.stringValue hasSuffix:@"/pushed"]; });
    [nav goForward:nil];
    Wait(^BOOL{ return [browser.addressField.stringValue hasSuffix:@"/pushed#h"]; });

    // A cross-document traversal can move both URL and currentItem while
    // the visible document is still loading its image.
    CHECK(nav.canStop && !nav.canGoForward);
    CHECK([view goToBackForwardListItem:prior]);
    Wait(^BOOL{ return Signal(@"prior") && nav.canStop && nav.canGoForward; });
    CHECK([browser.addressField.stringValue isEqual:[base stringByAppendingString:@"/pushed#h"]]);
    [nav stop:nil];
    Wait(^BOOL{ return Signal(@"prior.closed") && !view.loading; });

    // Both submissions happen before WebKit starts either one. A transient
    // idle notification must not discard the second submission.
    visit(base, @"/a");
    CHECK([nav openURL:[NSURL URLWithString:[base stringByAppendingString:@"/p1"]]]);
    NSString *pending = [base stringByAppendingString:@"/superseded"];
    CHECK([nav openURL:[NSURL URLWithString:pending]]);
    Wait(^BOOL{ return Signal(@"superseded") && nav.canStop; });
    CHECK([browser.addressField.stringValue isEqual:pending]);
    [nav stop:nil];
    Wait(^BOOL{ return Signal(@"superseded.closed") && !view.loading; });

    WKBackForwardListItem *slow = visit(other, @"/once");
    WKBackForwardListItem *drop = visit(other, @"/oncedrop");
    // Evict the two destinations from WebKit's page cache, then start
    // from mid-list so neither direction needs to change availability.
    for (int i = 0; i < 12; i++) visit(base, [NSString stringWithFormat:@"/p%d", i]);
    [nav goBack:nil];
    NSString *expected = [base stringByAppendingString:@"/p10"];
    BOOL (^stillHere)(void) = ^BOOL{
        return !view.loading && [view.URL.absoluteString isEqual:expected]
            && [browser.addressField.stringValue isEqual:expected];
    };
    Wait(stillHere);
    CHECK(nav.canGoBack && nav.canGoForward);
    CHECK([view goToBackForwardListItem:slow]);
    Wait(^BOOL{ return Signal(@"once") && nav.canStop; });
    CHECK([browser.addressField.stringValue isEqual:expected]);
    [nav stop:nil];
    Wait(^BOOL{ return Signal(@"once.closed") && stillHere(); });
    CHECK([view goToBackForwardListItem:drop]);
    Wait(^BOOL{ return Signal(@"dropped") && stillHere(); });
    CHECK([view.title hasPrefix:@"/p10-"]);

    // Some WebKit versions report the interrupted destination from both
    // getters. Closing the tab must still save the page the user saw.
    VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
    VeinSession *session = [browser featureOfClass:VeinSession.class];
    Wait(^BOOL{ return view.hidden; });
    WithHistoryCursor(view.backForwardList, drop, ^{
        WithReportedValue(view, @selector(URL), drop.URL, ^{
            [tabs closeWebViewWithoutConfirmation:view];
        });
    });
    CHECK(session.canReopenClosedTab);
    [session reopenClosedTab:nil];
    WKWebView *reopened = browser.webView;
    Wait(^BOOL{ return reopened.hidden || (!reopened.loading && [reopened.title hasPrefix:@"/p10-"]); });
    CHECK(!reopened.hidden && [reopened.URL.absoluteString isEqual:expected]);
    CheckOverlap(browser, base, other);
    CheckCancellation(browser, base, other);
    CheckReopenAndRetry(browser, base, other);
    VeinTestPass(browser);
}
