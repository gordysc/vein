#import "TestApp.h"

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Privacy check failed on line %d.\n", __LINE__); exit(1); \
} } while (0)
#define WAIT(condition) do { \
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:8]; \
    while (!(condition)) { \
        CHECK(end.timeIntervalSinceNow > 0); \
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]]; \
    } \
} while (0)

static NSURL *origin(NSString *key) {
    NSURL *url = [NSURL URLWithString:NSProcessInfo.processInfo.environment[key]];
    CHECK([url.scheme isEqual:@"http"] && [url.host isEqual:@"127.0.0.1"] && url.port);
    return url;
}

static NSString *evaluate(WKWebView *view, NSString *script) {
    __block NSString *value;
    __block BOOL done = NO;
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        CHECK(!error);
        value = result;
        done = YES;
    }];
    WAIT(done);
    return value;
}

// Use the app's own web view and delegates. The launcher bounds the entire test.
static void visit(WKWebView *view, NSURL *url, NSString *expected) {
    [view loadRequest:[NSURLRequest requestWithURL:url]];
    WAIT(!view.loading && [view.URL isEqual:url]);
    WAIT(![evaluate(view, @"document.querySelector('#boundary').textContent") hasPrefix:@"Waiting"]);
    NSString *result = evaluate(view, @"document.querySelector('#boundary').textContent + '/' + "
                                      "document.querySelector('#storage').textContent");
    CHECK([result isEqual:expected]);
}

void VeinTest(VeinBrowser *browser) {
    NSURL *first = origin(@"VEIN_PRIVACY_A");
    NSURL *second = origin(@"VEIN_PRIVACY_B");
    CHECK(![first.port isEqual:second.port]);
    WKWebView *view = browser.webView;
    WAIT(!view.loading && [browser isStartPage:view.URL]);
    visit(view, [first URLByAppendingPathComponent:@"VeinClear27"], @"Separated/Empty");
    evaluate(view, @"document.querySelector('#seed').click()");
    CHECK([evaluate(view, @"document.querySelector('#storage').textContent") isEqual:@"Stored"]);

    // Cookies span ports, localStorage must stay with the origin.
    visit(view, second, @"Second origin/Cookie only");
    visit(view, first, @"Separated/Local data present");
    VeinTestPass(browser);
}
