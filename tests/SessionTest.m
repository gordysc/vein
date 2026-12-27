#import "TestApp.h"
#import "Profile.h"
#import "Session.h"
#import "Tabs.h"
#import <unistd.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Session check failed on line %d\n", __LINE__); exit(1); \
} } while (0)

static void Wait(int line, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
    while (!ready()) {
        if (deadline.timeIntervalSinceNow < 0) {
            fprintf(stderr, "Session timeout on line %d\n", line);
            exit(1);
        }
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}
#define WAIT(condition) Wait(__LINE__, ^BOOL { return (condition); })

static NSDictionary *Snapshot(void) {
    return [NSClassFromString(@"VeinProfile") objectForKey:@"session.snapshot" error:NULL];
}

static NSURLRequest *Request(NSString *path) {
    NSString *base = NSProcessInfo.processInfo.environment[@"SESSION_URL"];
    CHECK([base hasPrefix:@"http://127.0.0.1:"]);
    return [NSURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:path]]];
}

static BOOL Loaded(WKWebView *view, NSString *path) {
    return !view.loading && [view.title isEqual:path] && [view.URL isEqual:Request(path).URL];
}

static NSButton *Button(NSView *view, NSString *title) {
    if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:title]) return (id)view;
    for (NSView *child in view.subviews) {
        NSButton *found = Button(child, title);
        if (found) return found;
    }
    return nil;
}

static void Seed(VeinBrowser *browser, VeinTabs *tabs) {
    WKWebView *first = browser.webView;
    WAIT(!first.loading && [browser isStartPage:first.URL]);
    [first loadRequest:Request(@"/one")];
    WKWebView *second = [tabs openRequest:Request(@"/two") background:YES];
    WKWebView *third = [tabs openRequest:Request(@"/three") background:YES];
    WAIT(Loaded(first, @"/one") && Loaded(second, @"/two") && Loaded(third, @"/three"));
    [tabs moveWebView:third toIndex:0];
    [tabs selectWebView:second];

    WKWebView *form = [tabs openRequest:Request(@"/form") background:YES];
    WAIT(Loaded(form, @"/submitted"));
    WKWebView *start = [tabs openRequest:nil background:YES];
    WAIT(!start.loading && [browser isStartPage:start.URL]);
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    configuration.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    WKWebView *temporary = [tabs openWithConfiguration:configuration background:YES];
    [temporary loadRequest:Request(@"/temporary")];
    WAIT(Loaded(temporary, @"/temporary"));
    CHECK(!temporary.configuration.websiteDataStore.isPersistent);
    NSArray *expected = @[Request(@"/three").URL.absoluteString, Request(@"/one").URL.absoluteString,
                          Request(@"/two").URL.absoluteString];
    CHECK([Snapshot()[@"tabs"] isEqual:expected]);
    CHECK([Snapshot()[@"selected"] isEqual:@2] && [Snapshot()[@"clean"] isEqual:@NO]);
    for (WKWebView *view in @[start, form, temporary]) [tabs closeWebViewWithoutConfirmation:view];
}

static void CheckRestored(VeinBrowser *browser, VeinTabs *tabs) {
    WAIT(tabs.webViews.count == 3);
    NSArray *views = tabs.webViews;
    CHECK(browser.webView == views[2]);
    WAIT(Loaded(views[0], @"/three") && Loaded(views[1], @"/one") && Loaded(views[2], @"/two"));
    CHECK([Snapshot()[@"clean"] isEqual:@NO]);
}

// Signal test success without invoking any normal termination callbacks.
static void Interrupt(void) {
    NSString *marker = NSProcessInfo.processInfo.environment[@"VEIN_TEST_MARKER"];
    CHECK([NSFileManager.defaultManager createFileAtPath:marker contents:nil attributes:nil]);
    _exit(0);
}

void VeinTest(VeinBrowser *browser) {
    NSString *phase = NSProcessInfo.processInfo.environment[@"SESSION_PHASE"];
    Class settings = NSClassFromString(@"VeinSession");
    VeinSession *session = [browser featureOfClass:settings];
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    CHECK(session && tabs && !session.canReopenClosedTab);
    if ([phase isEqual:@"seed"]) {
        CHECK(![settings restoreOnStartup:NULL]);
        CHECK([settings setRestoreOnStartup:YES error:NULL]);
        Seed(browser, tabs);
        CHECK(!session.canReopenClosedTab);
    } else if ([phase isEqual:@"interrupt"]) {
        CHECK([settings restoreOnStartup:NULL]);
        CheckRestored(browser, tabs);
        Interrupt();
    } else if ([phase isEqual:@"restore"] || [phase isEqual:@"discard"]) {
        BOOL restore = [phase isEqual:@"restore"];
        NSString *choice = restore ? @"Restore Tabs" : @"Start Fresh";
        WAIT(Button(browser.window.attachedSheet.contentView, choice));
        CHECK(tabs.webViews.count == 1);
        [Button(browser.window.attachedSheet.contentView, choice) performClick:nil];
        WAIT(!browser.window.attachedSheet);
        if (restore) {
            CheckRestored(browser, tabs);
            Interrupt(); // A second interruption must also require a decision.
        }
        WAIT(!Snapshot() && [browser isStartPage:browser.webView.URL]);
    } else if ([phase isEqual:@"reopen"]) {
        Seed(browser, tabs);
        NSArray *views = tabs.webViews;
        [tabs closeWebView:views[1]];
        WAIT(tabs.webViews.count == 2);
        [tabs closeWebView:views[2]];
        WAIT(tabs.webViews.count == 1);
        NSMenu *history = [NSApp.mainMenu itemWithTitle:@"History"].submenu;
        NSMenuItem *item = [history itemWithTitle:@"Reopen Closed Tab"];
        CHECK(item && session.canReopenClosedTab);
        NSEvent *shortcut = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
            modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagShift
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:browser.window.windowNumber
            context:nil characters:@"T" charactersIgnoringModifiers:@"T" isARepeat:NO keyCode:17];
        CHECK([NSApp.mainMenu performKeyEquivalent:shortcut]);
        WAIT(Loaded(browser.webView, @"/two"));
        [session reopenClosedTab:nil];
        WAIT(Loaded(browser.webView, @"/one"));
        CHECK(!session.canReopenClosedTab && tabs.webViews.count == 3);
        [tabs closeWebView:browser.webView];
        WAIT(session.canReopenClosedTab);
        CHECK([session clearRecoveryData:NULL]);
        [tabs selectWebView:tabs.webViews.firstObject];
        [tabs closeWebView:browser.webView];
        WAIT(tabs.webViews.count == 1);
        CHECK(!session.canReopenClosedTab && !Snapshot());
    } else if ([phase isEqual:@"disable"]) {
        CHECK([settings setRestoreOnStartup:NO error:NULL]);
        WAIT(!browser.webView.loading && [browser isStartPage:browser.webView.URL]);
        [browser.webView loadRequest:Request(@"/one")];
        WAIT(Loaded(browser.webView, @"/one"));
        CHECK(Snapshot());
    } else {
        CHECK([phase isEqual:@"fresh"]);
        WAIT([browser isStartPage:browser.webView.URL] && !browser.webView.loading);
        CHECK(tabs.webViews.count == 1 && !Snapshot() && !browser.window.attachedSheet);
    }
    VeinTestPass(browser);
}
