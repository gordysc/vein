#import "TestApp.h"
#import "Private.h"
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

void VeinTest(VeinBrowser *first) {
    NSString *base = NSProcessInfo.processInfo.environment[@"VEIN_FIXTURE_URL"];
    CHECK([base hasPrefix:@"http://127.0.0.1:"]);
    NSURL *url = [NSURL URLWithString:base];
    VeinBrowser *second = [VeinBrowser openRegularWindow];
    VeinBrowser *private = [VeinPrivate openWindow];
    CHECK(first.webView.configuration.websiteDataStore == second.webView.configuration.websiteDataStore);
    CHECK(!private.webView.configuration.websiteDataStore.persistent);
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
    [second.window performClose:nil];
    CHECK(!second.webView && [VeinBrowser.regularWindows isEqual:@[first]]);
    [private.window performClose:nil];
    CHECK([VeinBrowser.openBrowsers isEqual:@[first]]);
    VeinTestPass(first);
}
