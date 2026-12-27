#import "Steps.h"
#import "Session.h"
#import "Tabs.h"
#import <libproc.h>
#import <mach/mach.h>
#import <sys/time.h>

static void metric(const char *name, double value) {
    require(value > 0, "invalid measurement");
    fprintf(stderr, "Metric %s %.6f\n", name, value);
}

static void startup(const char *name) {
    struct proc_bsdinfo process;
    struct timeval now;
    require(gettimeofday(&now, NULL) == 0 &&
            proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &process, sizeof(process)) == sizeof(process),
            "process start time unavailable");
    metric(name, (now.tv_sec - (double)process.pbi_start_tvsec) * 1000
                 + (now.tv_usec - (double)process.pbi_start_tvusec) / 1000);
}

static void memory(const char *name) {
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    require(task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info,
                      &count) == KERN_SUCCESS, "RSS unavailable");
    if (name) metric(name, info.resident_size / 1048576.0);
    metric("peak", info.resident_size_max / 1048576.0);
}

static NSURL *page(int number) {
    return site(@"DESK_PORT", [NSString stringWithFormat:@"/%d", number]);
}

// Record completion inside the callback so the wait loop's polling interval
// doesn't round every switch up to 20 ms.
static void probe(VeinBrowser *browser, WKWebView *view, int number, double start) {
    __block BOOL done = NO;
    [view evaluateJavaScript:@"document.readyState === 'complete' && "
                              "document.querySelectorAll('li').length === 100 && "
                              "document.querySelector('li').offsetHeight > 0 && location.pathname"
           completionHandler:^(id value, NSError *error) {
        double end = NSProcessInfo.processInfo.systemUptime;
        require(!error && [value isEqual:page(number).path], "wrong document or layout");
        require(view == browser.webView && view.window && !view.hidden, "tab not foreground");
        if (start) metric("switch", (end - start) * 1000);
        done = YES;
    }];
    waitFor(^BOOL{ return done; });
}

static void closeTab(VeinTabs *tabs, NSUInteger index) {
    NSArray *before = tabs.webViews;
    WKWebView *view = before[index];
    [tabs closeWebView:view];
    waitFor(^BOOL{
        return tabs.webViews.count == before.count - 1 && ![tabs.webViews containsObject:view];
    });
}

static void browse(VeinBrowser *browser, VeinTabs *tabs) {
    begin(@"launch with one start page");
    startPage(browser);
    startup("launch");
    Class settings = NSClassFromString(@"VeinSession");
    VeinSession *session = [browser featureOfClass:settings];
    require(session && [settings setRestoreOnStartup:YES error:NULL], "cannot enable restore");
    for (int i = 1; i <= 30; i++) @autoreleasepool {
        begin([NSString stringWithFormat:@"open tab %d", i]);
        NSURLRequest *request = [NSURLRequest requestWithURL:page(i)];
        if (i == 1) [browser.webView loadRequest:request];
        else [tabs openRequest:request background:NO];
        loaded(browser.webView, page(i), page(i).path);
        require(tabs.webViews.count == i, "wrong tab count");
    }
    for (int i = 1; i <= 100; i++) @autoreleasepool {
        int number = (29 + 7 * i) % 30 + 1;
        begin([NSString stringWithFormat:@"switch %d to tab %d", i, number]);
        WKWebView *view = tabs.webViews[number - 1];
        require(view != browser.webView, "already selected");
        double start = NSProcessInfo.processInfo.systemUptime;
        [tabs selectWebView:view];
        probe(browser, view, number, start);
    }
    for (int i = 30; i >= 28; i--) @autoreleasepool {
        begin([NSString stringWithFormat:@"close tab %d", i]);
        closeTab(tabs, i - 1);
    }
    for (int i = 28; i <= 30; i++) @autoreleasepool {
        begin([NSString stringWithFormat:@"reopen tab %d", i]);
        require(session.canReopenClosedTab, "cannot reopen");
        [session reopenClosedTab:nil];
        loaded(browser.webView, page(i), page(i).path);
        require(tabs.webViews.count == i, "wrong tab count");
    }
    memory(NULL);
}

static void restore(VeinBrowser *browser, VeinTabs *tabs) {
    begin(@"restore 30 tabs and use tab 30");
    // Release the driver's strip snapshots before measuring closed tabs.
    @autoreleasepool {
        waitFor(^BOOL{ return tabs.webViews.count == 30; });
        require(browser.webView == tabs.webViews.lastObject, "wrong restored selection");
        loaded(browser.webView, page(30), page(30).path);
        probe(browser, browser.webView, 30, 0);
        startup("restore");
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
        memory("restored");
    }
    for (int i = 1; i < 30; i++) @autoreleasepool {
        begin([NSString stringWithFormat:@"close restored tab %d", i]);
        closeTab(tabs, 0);
    }
    begin(@"measure one remaining tab");
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    probe(browser, browser.webView, 30, 0);
    memory("closed");
}

void VeinTest(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    if ([NSProcessInfo.processInfo.environment[@"WORKLOAD_PHASE"] isEqual:@"restore"]) {
        restore(browser, tabs);
    } else {
        browse(browser, tabs);
    }
    // Quit with the window open so it belongs to the saved session.
    begin(@"quit Vein");
    VeinTestMarkPassed();
    [NSApp terminate:nil];
}
