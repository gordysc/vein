#import "TestApp.h"
#import "Tabs.h"

@protocol PrivateWindows
+ (VeinBrowser *)openWindow;
@end

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "External link assertion failed on line %d\n", __LINE__); exit(1); \
} } while (0)

static NSURL *Link(NSString *suffix) {
    NSString *origin = NSProcessInfo.processInfo.environment[@"VEIN_LINKS_ORIGIN"];
    CHECK([origin hasPrefix:@"http://127.0.0.1:"]);
    return [NSURL URLWithString:[origin stringByAppendingString:suffix]];
}

static void CheckPages(VeinBrowser *browser, VeinTabs *tabs, NSArray<NSString *> *paths) {
    CHECK(tabs.webViews.count == paths.count);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    for (NSUInteger i = 0; i < paths.count; i++) {
        WKWebView *view = tabs.webViews[i];
        NSURL *expected = Link(paths[i]);
        while (view.loading || ![view.title isEqual:@"Link fixture"]) {
            CHECK(deadline.timeIntervalSinceNow > 0);
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        CHECK([view.URL isEqual:expected]);
        CHECK(view.configuration.websiteDataStore.persistent);
        CHECK(!view.canGoBack);
    }
    CHECK(browser.webView == tabs.webViews.lastObject);
    while (![browser.addressField.stringValue isEqual:browser.webView.URL.absoluteString]) {
        CHECK(deadline.timeIntervalSinceNow > 0);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

void VeinTest(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    NSArray *cold = @[@"/first", @"/second?q=a%20b#part"];
    CheckPages(browser, tabs, cold);
    NSArray *original = tabs.webViews;

    id<NSApplicationDelegate> delegate = NSApp.delegate;
    [delegate application:NSApp openURLs:@[[NSURL URLWithString:@"file:///"],
                                            [NSURL URLWithString:@"https:///missing-host"],
                                            [NSURL URLWithString:@"javascript:void(0)"]]];
    CHECK([tabs.webViews isEqual:original]);
    CHECK(browser.webView == original.lastObject);

    // Exercise the frontmost private window when that feature is installed.
    Class<PrivateWindows> privateWindows = NSClassFromString(@"VeinPrivate");
    VeinBrowser *private = [privateWindows openWindow];
    VeinTabs *privateTabs = [private featureOfClass:NSClassFromString(@"VeinTabs")];
    NSArray *untouched = privateTabs.webViews;
    [delegate application:NSApp openURLs:@[Link(@"/third"), [NSURL URLWithString:@"about:blank"],
                                            Link(@"/fourth")]];
    CheckPages(browser, tabs, [cold arrayByAddingObjectsFromArray:@[@"/third", @"/fourth"]]);
    CHECK(tabs.webViews[0] == original[0] && tabs.webViews[1] == original[1]);
    if (privateWindows) {
        CHECK([privateTabs.webViews isEqual:untouched]);
        [private.window performClose:nil];
    }
    VeinTestPass(browser);
}
