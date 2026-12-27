#import "TestApp.h"

static NSString *step;

__attribute__((constructor))
static void driverLoaded(void) {
    fprintf(stderr, "Journey: driver loaded, waiting for the Vein window\n");
}

static void begin(NSString *name) {
    step = name;
    fprintf(stderr, "Journey: %s\n", step.UTF8String);
}

static void require(BOOL passed, const char *reason) {
    if (!passed) {
        fprintf(stderr, "FAILED: %s (%s)\n", step.UTF8String, reason);
        exit(1);
    }
}

static NSURL *site(NSString *portKey, NSString *path) {
    NSInteger port = NSProcessInfo.processInfo.environment[portKey].integerValue;
    require(port > 0 && port <= 65535, "missing fixture port");
    return [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%ld%@",
                                                          (long)port, path]];
}

static void waitFor(BOOL (^ready)(void)) {
    NSTimeInterval end = NSProcessInfo.processInfo.systemUptime + 10;
    while (!ready()) {
        require(NSProcessInfo.processInfo.systemUptime < end, "timed out");
        @autoreleasepool {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
    }
}

static void loaded(WKWebView *view, NSURL *url, NSString *title) {
    waitFor(^BOOL{
        return !view.loading && [view.URL isEqual:url] && [view.title isEqual:title];
    });
}
