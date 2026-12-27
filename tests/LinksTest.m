#import "TestApp.h"
#import "Profile.h"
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

// Launch Services delivers the first batch before the browser exists.
@interface ColdLinks : NSObject
@end

@implementation ColdLinks
+ (void)load {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(launch:)
        name:NSApplicationWillFinishLaunchingNotification object:nil];
}

+ (void)launch:(NSNotification *)notification {
    [NSApp.delegate application:NSApp openURLs:@[Link(@"/first"), [NSURL URLWithString:@"file:///"],
                                                Link(@"/second?q=a%20b#part")]];
}
@end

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
    // Check the live session both before and after an external URL opens
    // a replacement normal window while a private one remains open.
    NSDictionary *snapshot = [VeinProfile objectForKey:@"session.snapshot" error:NULL];
    NSDictionary *window = [snapshot[@"windows"] firstObject];
    CHECK([window[@"tabs"] count] == paths.count);
    CHECK([window[@"selected"] isEqual:@(paths.count - 1)]);
    CHECK([[window[@"tabs"] lastObject] isEqual:Link(paths.lastObject).absoluteString]);
    CHECK([snapshot[@"clean"] isEqual:@NO]);
}

void VeinTest(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    NSArray *cold = @[@"/first", @"/second?q=a%20b#part", @"/argument"];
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
    NSArray *warm = [cold arrayByAddingObjectsFromArray:@[@"/third", @"/fourth"]];
    CheckPages(browser, tabs, warm);
    CHECK([[tabs.webViews subarrayWithRange:NSMakeRange(0, original.count)] isEqual:original]);
    if (privateWindows) {
        CHECK([privateTabs.webViews isEqual:untouched]);
        [browser.window performClose:nil];
        CHECK(!browser.webView);
        [delegate application:NSApp openURLs:@[Link(@"/last")]];
        VeinBrowser *replacement = nil;
        for (NSWindow *window in NSApp.windows) {
            VeinBrowser *candidate = (id)window.windowController;
            if ([candidate isKindOfClass:VeinBrowser.class] && candidate != private && candidate.webView) {
                replacement = candidate;
            }
        }
        CHECK(replacement && replacement != browser);
        CheckPages(replacement, [replacement featureOfClass:NSClassFromString(@"VeinTabs")], @[@"/last"]);
        CHECK([privateTabs.webViews isEqual:untouched]);
        [private.window performClose:nil];
        VeinTestPass(replacement);
    } else {
        [delegate application:NSApp openURLs:@[Link(@"/last")]];
        CheckPages(browser, tabs, [warm arrayByAddingObject:@"/last"]);
        VeinTestPass(browser);
    }
}
