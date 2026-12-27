#import "Steps.h"
#import "Tabs.h"
#import <libproc.h>
#import <mach/mach.h>
#import <sys/time.h>

static void launchTime(void) {
    struct proc_bsdinfo process;
    struct timeval now;
    require(proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &process, sizeof(process)) == sizeof(process)
            && gettimeofday(&now, NULL) == 0, "process start time unavailable");
    double ms = (now.tv_sec - (double)process.pbi_start_tvsec) * 1000
              + (now.tv_usec - (double)process.pbi_start_tvusec) / 1000;
    fprintf(stderr, "Launch to start page: %.0f ms\n", ms);
}

static void sample(int round, NSHashTable *closed) {
    // Give deferred releases and the run loop the same time at every checkpoint.
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    require(task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info,
                      &count) == KERN_SUCCESS, "cannot measure resident memory");
    fprintf(stderr, "Round %d: Vein RSS %.1f MiB, closed views still alive %lu\n",
            round, info.resident_size / 1048576.0, (unsigned long)closed.allObjects.count);
}

static void cycle(VeinBrowser *browser, VeinTabs *tabs, NSHashTable *closed, int round) {
    WKWebView *original = browser.webView;
    for (unsigned i = 1; i <= 3; i++) {
        begin([NSString stringWithFormat:@"round %d open tab %u", round, i]);
        NSURLRequest *request = [NSURLRequest requestWithURL:site(@"DESK_PORT", @"/")];
        WKWebView *view = [tabs openRequest:request background:NO];
        loaded(view, site(@"DESK_PORT", @"/signin"), @"Sign in");
        require(tabs.webViews.count == i + 1 && browser.webView == view, "tab selection");
        begin([NSString stringWithFormat:@"round %d navigate tab %u", round, i]);
        NSURL *next = site(@"DESK_PORT", @"/signed-out");
        [view loadRequest:[NSURLRequest requestWithURL:next]];
        loaded(view, next, @"Signed out");
        require(view.canGoBack, "missing history");
    }
    for (unsigned i = 3; i >= 1; i--) {
        begin([NSString stringWithFormat:@"round %d close tab %u", round, i]);
        WKWebView *view = browser.webView;
        [closed addObject:view];
        [tabs closeWebView:view];
        waitFor(^BOOL{ return tabs.webViews.count == i && ![tabs.webViews containsObject:view]; });
    }
    require(browser.webView == original, "original tab lost");
}

void VeinTest(VeinBrowser *browser) {
    begin(@"launch with one start page");
    waitFor(^BOOL{ return !browser.webView.loading && [browser isStartPage:browser.webView.URL]; });
    launchTime();
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    require(tabs.webViews.count == 1, "expected one tab");
    NSHashTable *closed = [NSHashTable weakObjectsHashTable];
    for (int round = 0; round <= 10; round++) {
        if (round) {
            @autoreleasepool {
                cycle(browser, tabs, closed, round);
            }
        }
        if (round % 2 == 0) {
            @autoreleasepool {
                sample(round, closed);
            }
        }
    }
    begin(@"close the test window");
    VeinTestPass(browser);
}
