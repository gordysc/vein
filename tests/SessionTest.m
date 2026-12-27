#import "TestApp.h"
#import "HistoryCursor.h"
#import "Profile.h"
#import "Session.h"
#import "Tabs.h"
#import "Trust.h"
#import <unistd.h>
#import <sys/stat.h>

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
    return !view.loading && [view.title isEqual:Request(path).URL.path] && [view.URL isEqual:Request(path).URL];
}

static NSButton *Button(NSView *view, NSString *title) {
    if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:title]) return (id)view;
    for (NSView *child in view.subviews) {
        NSButton *found = Button(child, title);
        if (found) return found;
    }
    return nil;
}

static BOOL failedLoad;
static BOOL closeDuringPolicy;

// Emulate #23 without requiring it in this branch. The test feature can
// claim the initial page before or after VeinSession in registration order.
@interface SessionFixture : NSObject <VeinNavigationObserver>
@end
@implementation SessionFixture {
    __weak VeinBrowser *_browser;
}
VEIN_FEATURE(SessionFixture)
- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) _browser = browser;
    return self;
}
// Intercept a history action while Trust still owns its policy decision.
- (BOOL)webView:(WKWebView *)view handleModifiedClick:(WKNavigationAction *)action {
    if (!closeDuringPolicy || action.navigationType != WKNavigationTypeBackForward) return NO;
    closeDuringPolicy = NO;
    VeinTabs *tabs = [_browser featureOfClass:NSClassFromString(@"VeinTabs")];
    [tabs closeWebViewWithoutConfirmation:view];
    return YES;
}
- (BOOL)hasPendingExternalURLs {
    return [NSProcessInfo.processInfo.environment[@"SESSION_PHASE"] hasPrefix:@"cold"];
}
- (BOOL)openInitialPage {
    if (!self.hasPendingExternalURLs) return NO;
    [_browser.webView loadRequest:Request(@"/external")];
    return YES;
}
- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation
       withError:(NSError *)error {
    if (error.code != NSURLErrorCancelled) failedLoad = YES;
}
- (void)webView:(WKWebView *)view willAllowNavigationAction:(WKNavigationAction *)action {
    if ([action.request.URL.path isEqual:@"/cleared"]) {
        VeinSession *session = [_browser featureOfClass:NSClassFromString(@"VeinSession")];
        CHECK([session clearRecoveryData:NULL]);
    }
}
@end

static BOOL Saved(NSString *path) {
    return [Snapshot()[@"tabs"] containsObject:Request(path).URL.absoluteString];
}

static void CheckReload(VeinBrowser *browser, VeinTabs *tabs, VeinSession *session) {
    WKWebView *view = [tabs openRequest:Request(@"/prior") background:NO];
    WAIT(Loaded(view, @"/prior"));
    WKBackForwardListItem *item = view.backForwardList.currentItem;
    [view loadRequest:Request(@"/reloaded")];
    WAIT(Loaded(view, @"/reloaded") && Saved(@"/reloaded"));
    [view evaluateJavaScript:@"document.title='Before reload'" completionHandler:nil];
    WAIT([view.title isEqual:@"Before reload"]);
    // Keep the cursor at the interrupted destination through commit and close.
    WithHistoryCursor(view.backForwardList, item, ^{
        CHECK([view reload]);
        WAIT(Loaded(view, @"/reloaded"));
        CHECK(Saved(@"/reloaded") && !Saved(@"/prior"));
        [tabs closeWebViewWithoutConfirmation:view];
    });
    CHECK(session.canReopenClosedTab);
    [session reopenClosedTab:nil];
    WAIT(Loaded(browser.webView, @"/reloaded"));
    CHECK(Saved(@"/reloaded") && !Saved(@"/prior"));
    [tabs closeWebViewWithoutConfirmation:browser.webView];
    CHECK([session clearRecoveryData:NULL]);
}

static void CheckPendingBack(VeinBrowser *browser, VeinTabs *tabs, VeinSession *session) {
    NSString *home = NSProcessInfo.processInfo.environment[@"VEIN_TEST_HOME"];
    NSString *pending = [home stringByAppendingPathComponent:@"back-pending"];
    WKWebView *view = [tabs openRequest:Request(@"/history") background:NO];
    WAIT(Loaded(view, @"/history"));
    WKBackForwardListItem *target = view.backForwardList.currentItem;
    // Evict the target from WebKit's page cache so Back needs a response.
    for (NSUInteger i = 0; i < 10; i++) {
        NSString *path = [NSString stringWithFormat:@"/step%lu", i];
        [view loadRequest:Request(path)];
        WAIT(Loaded(view, path));
    }
    [view loadRequest:Request(@"/current")];
    WAIT(Loaded(view, @"/current"));
    [view goToBackForwardListItem:target];
    WAIT([NSFileManager.defaultManager fileExistsAtPath:pending]);
    CHECK(view.loading && Saved(@"/current"));
    [view stopLoading];
    WAIT(!view.loading);
    CHECK(Saved(@"/current") && !Saved(@"/history"));

    CHECK([NSFileManager.defaultManager removeItemAtPath:pending error:NULL]);
    [view goToBackForwardListItem:target];
    WAIT([NSFileManager.defaultManager fileExistsAtPath:pending]);
    CHECK(view.loading && Saved(@"/current"));
    [tabs closeWebViewWithoutConfirmation:view];
    [session reopenClosedTab:nil];
    CHECK(Saved(@"/current"));
    WAIT(Loaded(browser.webView, @"/current"));
    [tabs closeWebViewWithoutConfirmation:browser.webView];
    CHECK([session clearRecoveryData:NULL]);
}

static void CheckNavigations(VeinBrowser *browser, VeinTabs *tabs, VeinSession *session) {
    WKWebView *view = browser.webView;
    WAIT(!view.loading && [browser isStartPage:view.URL]);
    CheckReload(browser, tabs, session);
    CheckPendingBack(browser, tabs, session);
    WKWebView *early = [tabs openRequest:Request(@"/previous") background:NO];
    WAIT(Loaded(early, @"/previous"));
    [early loadRequest:Request(@"/visible")];
    WAIT(Loaded(early, @"/visible"));
    closeDuringPolicy = YES;
    [early goBack];
    WAIT(!closeDuringPolicy);
    [session reopenClosedTab:nil];
    CHECK(Saved(@"/visible"));
    WAIT(Loaded(browser.webView, @"/visible"));
    [tabs closeWebViewWithoutConfirmation:browser.webView];
    CHECK([session clearRecoveryData:NULL]);

    [view loadRequest:Request(@"/302")];
    WAIT(Loaded(view, @"/result302"));
    CHECK(Saved(@"/result302"));
    [view loadRequest:Request(@"/post307")];
    WAIT(Loaded(view, @"/result307"));
    [view evaluateJavaScript:@"history.pushState({}, '', '/after-post')" completionHandler:nil];
    WAIT([view.URL.path isEqual:@"/after-post"]);
    CHECK(!Snapshot());
    [view loadRequest:Request(@"/post303")];
    WAIT(Loaded(view, @"/result303"));
    CHECK(Saved(@"/result303"));
    [view loadRequest:Request(@"/clear-redirect")];
    WAIT(Loaded(view, @"/cleared"));
    CHECK(!Snapshot());

    // A subresource can keep loading long after the document commits.
    WKWebView *stream = [tabs openRequest:Request(@"/stream") background:NO];
    WAIT([stream.title isEqual:@"/stream"] && Saved(@"/stream"));
    [stream evaluateJavaScript:@"history.pushState({}, '', '/reading')" completionHandler:nil];
    WAIT(Saved(@"/reading"));
    // Moving between middle entries doesn't change canGoBack or canGoForward.
    [stream evaluateJavaScript:@"history.pushState({}, '', '/middle'); history.pushState({}, '', '/last')"
             completionHandler:nil];
    WAIT(Saved(@"/last"));
    [stream goBack];
    WAIT(Saved(@"/middle"));
    [stream goBack];
    WAIT(Saved(@"/reading"));
    [stream goBack];
    WAIT(Saved(@"/stream"));
    [stream goForward];
    WAIT(Saved(@"/reading"));
    CHECK(stream.loading);
    [tabs closeWebViewWithoutConfirmation:stream];
    [session reopenClosedTab:nil];
    WAIT(Loaded(browser.webView, @"/reading"));
    [tabs closeWebViewWithoutConfirmation:browser.webView];
    CHECK([session clearRecoveryData:NULL]);

    [view loadRequest:Request(@"/spa")];
    WAIT(Loaded(view, @"/spa"));
    [view evaluateJavaScript:@"history.pushState({}, '', '/article')" completionHandler:nil];
    WAIT(Saved(@"/article"));
    // WebKit's native Back and Forward send different notifications from
    // history.back() and history.forward() on the same document.
    WAIT(!view.loading);
    [view goBack];
    WAIT(Loaded(view, @"/spa"));
    WAIT(Saved(@"/spa"));
    [view goForward];
    WAIT(!view.loading && [view.URL.path isEqual:@"/article"]);
    WAIT(Saved(@"/article"));
    [view evaluateJavaScript:@"history.back()" completionHandler:nil];
    WAIT([view.URL.path isEqual:@"/spa"]);
    WAIT(Saved(@"/spa"));
    [view evaluateJavaScript:@"history.forward()" completionHandler:nil];
    WAIT([view.URL.path isEqual:@"/article"]);
    WAIT(Saved(@"/article"));
    [view evaluateJavaScript:@"history.replaceState({}, '', '/' + 'a'.repeat(8200))" completionHandler:nil];
    WAIT(!Snapshot());
    [view evaluateJavaScript:@"history.replaceState({}, '', '/item#section')" completionHandler:nil];
    WAIT(Saved(@"/item#section"));
    CHECK(!Saved(@"/spa") && !Saved(@"/article"));
    [view.navigationDelegate webViewWebContentProcessDidTerminate:view];
    CHECK(Saved(@"/item#section"));
    [tabs closeWebViewWithoutConfirmation:view];
    CHECK(session.canReopenClosedTab);
    [session reopenClosedTab:nil];
    CHECK(Saved(@"/item#section"));
    [tabs closeWebViewWithoutConfirmation:browser.webView];
    CHECK(session.canReopenClosedTab);
    [session reopenClosedTab:nil];
    WAIT(Loaded(browser.webView, @"/item#section"));
    [browser.webView loadRequest:Request(@"/offline")];
    WAIT(Loaded(browser.webView, @"/offline"));
    [tabs closeWebViewWithoutConfirmation:browser.webView];
    failedLoad = NO;
    [session reopenClosedTab:nil];
    WAIT(failedLoad);
    CHECK(Saved(@"/offline"));
    [tabs closeWebViewWithoutConfirmation:browser.webView];
    CHECK(session.canReopenClosedTab);
}

static void CheckPending(VeinBrowser *browser, VeinTabs *tabs, NSString *phase) {
    BOOL cold = [phase hasPrefix:@"cold"];
    BOOL discard = [phase hasSuffix:@"discard"];
    BOOL clean = [phase isEqual:@"cold-clean"];
    NSString *title = discard ? @"Start Fresh" : @"Restore Tabs";
    if (!clean) WAIT(Button(browser.window.attachedSheet.contentView, title));
    WKWebView *external = cold ? browser.webView : [tabs openRequest:Request(@"/external") background:NO];
    WAIT(Loaded(external, @"/external"));
    if (!clean) {
        [Button(browser.window.attachedSheet.contentView, title) performClick:nil];
        WAIT(!browser.window.attachedSheet);
    }
    if (discard) {
        WAIT([browser isStartPage:tabs.webViews.firstObject.URL]);
        CHECK(tabs.webViews.count == 2 && !Saved(@"/three"));
    } else {
        WAIT(tabs.webViews.count == 4);
        WAIT(Loaded(tabs.webViews[cold ? 1 : 0], @"/three") &&
             Loaded(tabs.webViews[2], @"/one") && Loaded(tabs.webViews[3], @"/two"));
    }
    CHECK(browser.webView == external && Loaded(external, @"/external"));
}

static void CheckLimit(VeinBrowser *browser, VeinTabs *tabs, VeinSession *session) {
    WAIT(!browser.webView.loading && [browser isStartPage:browser.webView.URL]);
    for (int i = 0; i < 21; i++) {
        @autoreleasepool {
            NSString *path = [NSString stringWithFormat:@"/limit-%d", i];
            WKWebView *view = [tabs openRequest:Request(path) background:NO];
            WAIT(Loaded(view, path));
            [tabs closeWebViewWithoutConfirmation:view];
        }
    }
    NSMenu *history = [NSApp.mainMenu itemWithTitle:@"History"].submenu;
    NSMenuItem *item = [history itemWithTitle:@"Reopen Closed Tab"];
    for (int i = 20; i > 0; i--) {
        CHECK(session.canReopenClosedTab && [NSApp sendAction:item.action to:item.target from:item]);
        CHECK(Saved([NSString stringWithFormat:@"/limit-%d", i]));
    }
    CHECK(!session.canReopenClosedTab && !Saved(@"/limit-0"));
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
    VeinTestMarkPassed();
    _exit(0);
}

void VeinTest(VeinBrowser *browser) {
    NSString *phase = NSProcessInfo.processInfo.environment[@"SESSION_PHASE"];
    Class settings = NSClassFromString(@"VeinSession");
    VeinSession *session = [browser featureOfClass:settings];
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    CHECK(session && tabs && !session.canReopenClosedTab);
    if ([phase isEqual:@"write-failure"]) {
        WAIT(Button(browser.window.attachedSheet.contentView, @"Restore Tabs"));
        NSString *home = NSProcessInfo.processInfo.environment[@"VEIN_TEST_HOME"];
        NSString *directory = [home stringByAppendingPathComponent:@"Library/Application Support/Vein"];
        CHECK(chmod(directory.fileSystemRepresentation, 0500) == 0);
        [Button(browser.window.attachedSheet.contentView, @"Restore Tabs") performClick:nil];
        WAIT(Button(browser.window.attachedSheet.contentView, @"OK"));
        CHECK(chmod(directory.fileSystemRepresentation, 0700) == 0);
        [Button(browser.window.attachedSheet.contentView, @"OK") performClick:nil];
        WAIT(!browser.window.attachedSheet && [browser isStartPage:browser.webView.URL]);
        CHECK(Saved(@"/three") && tabs.webViews.count == 1);
        // The alert promised recovery on restart. A successor must keep
        // that snapshot even though writes are possible again.
        NSDictionary *preserved = Snapshot();
        VeinBrowser *other = [VeinBrowser new];
        [other showWindow:nil];
        WAIT(!other.webView.loading && [other isStartPage:other.webView.URL]);
        [browser.window performClose:nil];
        WAIT(!browser.window.visible);
        CHECK([Snapshot() isEqual:preserved]);
        VeinTestPass(other);
        return;
    } else if ([phase hasPrefix:@"cold"] || [phase hasPrefix:@"pending"]) {
        CheckPending(browser, tabs, phase);
    } else if ([phase isEqual:@"navigations"]) {
        CheckNavigations(browser, tabs, session);
    } else if ([phase isEqual:@"limit"]) {
        CheckLimit(browser, tabs, session);
    } else if ([phase isEqual:@"seed"]) {
        CHECK(![settings restoreOnStartup:NULL]);
        CHECK([settings setRestoreOnStartup:YES error:NULL]);
        Seed(browser, tabs);
        CHECK(!session.canReopenClosedTab);
        // A second window must leave the running session undisturbed.
        NSDictionary *live = Snapshot();
        VeinBrowser *other = [VeinBrowser new];
        [other showWindow:nil];
        WAIT((!other.webView.loading && [other isStartPage:other.webView.URL]) || other.window.attachedSheet);
        CHECK(!other.window.attachedSheet && [Snapshot() isEqual:live]);
        [other.webView loadRequest:Request(@"/other")];
        WAIT(Loaded(other.webView, @"/other"));
        CHECK([Snapshot() isEqual:live]);
        [other.window performClose:nil];
        WAIT(!other.window.visible);
        CHECK([Snapshot() isEqual:live]);
        // Quit with another window and sheet open. A late external link
        // must not claim ownership of the clean snapshot during shutdown.
        VeinBrowser *second = [VeinBrowser openWindowWithPrivateDataStore:nil];
        WAIT(!second.webView.loading && [second isStartPage:second.webView.URL]);
        [[NSAlert new] beginSheetModalForWindow:second.window completionHandler:nil];
        [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification
            object:browser.window queue:nil usingBlock:^(NSNotification *note) {
            [NSRunLoop.mainRunLoop performInModes:@[NSRunLoopCommonModes] block:^{
                CHECK(!browser.webView && !second.webView);
                NSDictionary *saved = Snapshot();
                CHECK([saved[@"clean"] isEqual:@YES]);
                [NSApp.delegate application:NSApp openURLs:@[Request(@"/late").URL]];
                CHECK([Snapshot() isEqual:saved]);
                VeinTestMarkPassed();
            }];
        }];
        [NSApp terminate:nil];
        return;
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
        NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 160, 80)
            styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        [browser.window beginSheet:sheet completionHandler:nil];
        WAIT(browser.window.attachedSheet == sheet);
        [NSApp.mainMenu performKeyEquivalent:shortcut];
        CHECK(tabs.webViews.count == 1 && !session.canReopenClosedTab);
        [browser.window endSheet:sheet];
        WAIT(!browser.window.attachedSheet);
        [browser.window miniaturize:nil];
        WAIT(browser.window.miniaturized);
        [NSApp.mainMenu performKeyEquivalent:shortcut];
        CHECK(tabs.webViews.count == 1);
        [browser.window deminiaturize:nil];
        WAIT(!browser.window.miniaturized);
        [browser.window makeKeyAndOrderFront:nil];
        CHECK([NSApp.mainMenu performKeyEquivalent:shortcut]);
        WAIT(Loaded(browser.webView, @"/two"));
        [session reopenClosedTab:nil];
        WAIT(Loaded(browser.webView, @"/one"));
        CHECK(!session.canReopenClosedTab && tabs.webViews.count == 3);
        [tabs closeWebView:browser.webView];
        WAIT(session.canReopenClosedTab);
        CHECK([session clearRecoveryData:NULL]);
        // Selecting a cleared tab must not replace the profile with another
        // identical empty snapshot. Atomic profile writes change the inode.
        NSString *home = NSProcessInfo.processInfo.environment[@"VEIN_TEST_HOME"];
        NSString *profile = [home stringByAppendingPathComponent:@"Library/Application Support/Vein/profile.plist"];
        struct stat before, after;
        CHECK(stat(profile.fileSystemRepresentation, &before) == 0);
        [tabs selectWebView:tabs.webViews.firstObject];
        CHECK(stat(profile.fileSystemRepresentation, &after) == 0 && before.st_ino == after.st_ino);
        [tabs closeWebView:browser.webView];
        WAIT(tabs.webViews.count == 1);
        CHECK(!session.canReopenClosedTab && !Snapshot());
    } else if ([phase isEqual:@"disable"]) {
        CHECK([settings setRestoreOnStartup:NO error:NULL]);
        WAIT(!browser.webView.loading && [browser isStartPage:browser.webView.URL]);
        [browser.webView loadRequest:Request(@"/one")];
        WAIT(Loaded(browser.webView, @"/one"));
        VeinBrowser *other = [VeinBrowser new];
        [other showWindow:nil];
        WAIT(!other.webView.loading && [other isStartPage:other.webView.URL]);
        [other.webView loadRequest:Request(@"/other")];
        WAIT(Loaded(other.webView, @"/other"));
        CHECK(Saved(@"/one") && !Saved(@"/other"));
        [browser.window performClose:nil];
        WAIT(!browser.window.visible);
        CHECK(Saved(@"/other") && !Saved(@"/one"));
        VeinTestPass(other);
        return;
    } else {
        CHECK([phase isEqual:@"fresh"]);
        WAIT([browser isStartPage:browser.webView.URL] && !browser.webView.loading);
        CHECK(tabs.webViews.count == 1 && !Snapshot() && !browser.window.attachedSheet);
    }
    VeinTestPass(browser);
}
