#import "TestApp.h"
#import "Navigation.h"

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
    VeinTestPass(browser);
}
