#import "TestApp.h"
#import "Tabs.h"

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "External link assertion failed on line %d\n", __LINE__); exit(1); \
} } while (0)

static NSURL *Link(NSString *suffix) {
    NSString *origin = NSProcessInfo.processInfo.environment[@"VEIN_LINKS_ORIGIN"];
    CHECK([origin hasPrefix:@"http://127.0.0.1:"]);
    return [NSURL URLWithString:[origin stringByAppendingString:suffix]];
}

static void CheckPages(VeinTabs *tabs, NSArray<NSString *> *paths) {
    CHECK(tabs.webViews.count == paths.count);
    for (NSUInteger i = 0; i < paths.count; i++) {
        WKWebView *view = tabs.webViews[i];
        NSURL *expected = Link(paths[i]);
        while (view.loading || ![view.title isEqual:@"Link fixture"]) {
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        CHECK([view.URL isEqual:expected]);
        CHECK(!view.canGoBack);
    }
}

void VeinTest(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    NSArray *cold = @[@"/first", @"/second?q=a%20b#part"];
    CheckPages(tabs, cold);
    NSArray *original = tabs.webViews;
    CHECK(browser.webView == original.lastObject);

    id<NSApplicationDelegate> delegate = NSApp.delegate;
    [delegate application:NSApp openURLs:@[[NSURL URLWithString:@"file:///"],
                                            [NSURL URLWithString:@"https:///missing-host"],
                                            [NSURL URLWithString:@"javascript:void(0)"]]];
    CHECK([tabs.webViews isEqual:original]);
    CHECK(browser.webView == original.lastObject);

    [delegate application:NSApp openURLs:@[Link(@"/third"), [NSURL URLWithString:@"about:blank"],
                                            Link(@"/fourth")]];
    CheckPages(tabs, [cold arrayByAddingObjectsFromArray:@[@"/third", @"/fourth"]]);
    CHECK(tabs.webViews[0] == original[0] && tabs.webViews[1] == original[1]);
    CHECK(browser.webView == tabs.webViews.lastObject);
    VeinTestPass(browser);
}
