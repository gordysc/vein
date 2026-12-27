#import "TestApp.h"
#import "HistoryCursor.h"
#import "Profile.h"
#import "Private.h"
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

static BOOL Deferred(VeinTabs *tabs, NSUInteger index, NSString *path) {
    WKWebView *view = tabs.webViews[index];
    return !view.loading && !view.URL && [[tabs deferredURLForWebView:view] isEqual:Request(path).URL];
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
static BOOL cancelQuit;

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
- (BOOL)windowShouldClose {
    if (!cancelQuit) return YES;
    cancelQuit = NO;
    return NO;
}
// Intercept a history action while Trust still owns its policy decision.
- (BOOL)webView:(WKWebView *)view handleModifiedClick:(WKNavigationAction *)action {
    if (!closeDuringPolicy || action.navigationType != WKNavigationTypeBackForward) return NO;
    closeDuringPolicy = NO;
    VeinTabs *tabs = [_browser featureOfClass:NSClassFromString(@"VeinTabs")];
    [tabs closeWebViewWithoutConfirmation:view];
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
    for (NSDictionary *window in Snapshot()[@"windows"]) {
        if ([window[@"tabs"] containsObject:Request(path).URL.absoluteString]) return YES;
    }
    return NO;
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

static void CheckWindows(VeinBrowser *front, BOOL restored) {
    WAIT(VeinBrowser.openBrowsers.count == 3 && VeinBrowser.regularWindows.firstObject == front);
    CHECK(!NSApp.mainWindow || NSApp.mainWindow == front.window);
    NSArray *windows = VeinBrowser.regularWindows;
    CHECK(windows.count == 3);
    for (VeinBrowser *browser in windows) {
        CHECK(browser.window.visible && browser.window.screen);
    }
    VeinBrowser *middle = windows[1], *back = windows[2];
    VeinTabs *tabs = [middle featureOfClass:VeinTabs.class];
    CHECK(tabs.webViews.count == 2 && middle.webView == tabs.webViews[0]);
    WAIT(Loaded(middle.webView, @"/middle"));
    if (restored) CHECK(Deferred(tabs, 1, @"/background"));
    else CHECK(Loaded(tabs.webViews[1], @"/background"));
    VeinTabs *backTabs = [back featureOfClass:VeinTabs.class];
    CHECK(backTabs.webViews.count == 1);
    WAIT(Loaded(back.webView, @"/back"));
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
        CHECK(Deferred(tabs, cold ? 1 : 0, @"/three") &&
              Deferred(tabs, 2, @"/one") && Deferred(tabs, 3, @"/two"));
    }
    CHECK(browser.webView == external && Loaded(external, @"/external"));
    if (discard) {
        CHECK(VeinBrowser.openBrowsers.count == 1);
        return;
    }
    CheckWindows(browser, YES);
    VeinSession *session = [browser featureOfClass:VeinSession.class];
    CHECK([session clearRecoveryData:NULL]);
    // Changing focus and closing other windows cannot repopulate cleared data.
    for (VeinBrowser *other in VeinBrowser.regularWindows) {
        if (other != browser) [other.window performClose:nil];
    }
    CHECK(!Snapshot() && VeinBrowser.openBrowsers.count == 1);
}

@interface VeinSession (RecoveryTest)
+ (NSArray *)boundedWindows:(NSArray *)windows;
@end

static void CheckBudget(void) {
    NSMutableArray *addresses = [NSMutableArray array];
    for (int i = 0; i < 130; i++) {
        [addresses addObject:Request([NSString stringWithFormat:@"/budget-%d", i]).URL.absoluteString];
    }
    NSArray *windows = [VeinSession boundedWindows:@[@{@"tabs": addresses, @"selected": @128, @"pinnedCount": @5},
                                                     @{@"tabs": addresses, @"selected": @7, @"pinnedCount": @7},
                                                     @{@"tabs": addresses, @"selected": @0, @"pinnedCount": @2}]];
    CHECK(windows.count == 3);
    CHECK([windows[0][@"tabs"] isEqual:[addresses subarrayWithRange:NSMakeRange(3, 126)]]);
    CHECK([windows[0][@"selected"] isEqual:@125]);
    CHECK(([windows[0][@"pinned"] isEqual:@[@0, @1]]));
    CHECK(!windows[1][@"pinned"] && [windows[2][@"pinned"] isEqual:@[@0]]);
    CHECK([windows[1][@"tabs"] isEqual:@[addresses[7]]] && [windows[1][@"selected"] isEqual:@0]);
    CHECK([windows[2][@"tabs"] isEqual:@[addresses[0]]] && [windows[2][@"selected"] isEqual:@0]);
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
    NSDictionary *window = [Snapshot()[@"windows"] firstObject];
    CHECK([window[@"tabs"] isEqual:expected]);
    CHECK([window[@"selected"] isEqual:@2] && [Snapshot()[@"clean"] isEqual:@NO]);
    for (WKWebView *view in @[start, form, temporary]) [tabs closeWebViewWithoutConfirmation:view];
}

static VeinBrowser *NewWindow(VeinBrowser *source) {
    NSMenu *file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
    NSMenuItem *item = [file itemWithTitle:@"New Window"];
    CHECK(item && [item.keyEquivalent isEqual:@"n"] && item.keyEquivalentModifierMask == NSEventModifierFlagCommand);
    NSEvent *shortcut = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:source.window.windowNumber context:nil characters:@"n" charactersIgnoringModifiers:@"n"
        isARepeat:NO keyCode:45];
    CHECK([NSApp.mainMenu performKeyEquivalent:shortcut]);
    VeinBrowser *browser = VeinBrowser.regularWindows.firstObject;
    CHECK(browser != source);
    CHECK([browser isKindOfClass:VeinBrowser.class] && !browser.privateBrowsing);
    WAIT(!browser.webView.loading && [browser isStartPage:browser.webView.URL]);
    return browser;
}

static void CheckRestored(VeinBrowser *browser, VeinTabs *tabs) {
    WAIT(tabs.webViews.count == 3);
    NSArray *views = tabs.webViews;
    CHECK(browser.webView == views[2]);
    WAIT(Loaded(views[2], @"/two"));
    CHECK(Deferred(tabs, 0, @"/three") && Deferred(tabs, 1, @"/one"));
    CHECK([Snapshot()[@"clean"] isEqual:@NO]);
}

// Signal test success without invoking any normal termination callbacks.
static void Interrupt(void) {
    VeinTestMarkPassed();
    _exit(0);
}

void VeinTest(VeinBrowser *browser) {
    NSString *phase = NSProcessInfo.processInfo.environment[@"SESSION_PHASE"];
    browser = VeinBrowser.regularWindows.firstObject;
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
        CheckBudget();
        CheckLimit(browser, tabs, session);
    } else if ([phase isEqual:@"seed"]) {
        CHECK(![settings restoreOnStartup:NULL]);
        CHECK([settings setRestoreOnStartup:YES error:NULL]);
        [browser.window miniaturize:nil];
        WAIT(browser.window.miniaturized);
        VeinBrowser *closed = NewWindow(browser);
        CHECK(browser.window.miniaturized);
        [closed.webView loadRequest:Request(@"/closed")];
        WAIT(Loaded(closed.webView, @"/closed"));
        [closed.window performClose:nil];
        CHECK(!Saved(@"/closed"));
        [browser.window deminiaturize:nil];
        WAIT(!browser.window.miniaturized);
        Seed(browser, tabs);
        CHECK(!session.canReopenClosedTab);
        VeinBrowser *second = NewWindow(browser);
        [second.webView loadRequest:Request(@"/back")];
        WAIT(Loaded(second.webView, @"/back"));
        VeinBrowser *third = NewWindow(second);
        [third.webView loadRequest:Request(@"/middle")];
        VeinTabs *middle = [third featureOfClass:VeinTabs.class];
        WKWebView *background = [middle openRequest:Request(@"/background") background:YES];
        WAIT(Loaded(third.webView, @"/middle") && Loaded(background, @"/background"));
        [browser.window makeKeyAndOrderFront:nil];
        if (!browser.window.mainWindow) {
            [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification
                                                               object:browser.window];
        }
        CheckWindows(browser, NO);
        CHECK(Saved(@"/two") && Saved(@"/middle") && Saved(@"/back"));
        // A cancelled Quit must leave both the live pages and recovery active.
        cancelQuit = YES;
        [NSApp terminate:nil];
        CHECK(!cancelQuit && [Snapshot()[@"clean"] isEqual:@NO]);
        [middle selectWebView:background];
        WAIT([Snapshot()[@"windows"][1][@"selected"] isEqual:@1]);
        [middle selectWebView:middle.webViews[0]];
        CheckWindows(browser, NO);
        // Quit with a private window and a sheet in front.
        // A late external link must not replace the saved layout.
        VeinBrowser *private = [VeinPrivate openWindow];
        WAIT(!private.webView.loading && [private isStartPage:private.webView.URL]);
        [private.webView loadRequest:Request(@"/private")];
        WAIT(Loaded(private.webView, @"/private"));
        CHECK(!Saved(@"/private"));
        [[NSAlert new] beginSheetModalForWindow:private.window completionHandler:nil];
        [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification
            object:browser.window queue:nil usingBlock:^(NSNotification *note) {
            [NSRunLoop.mainRunLoop performInModes:@[NSRunLoopCommonModes] block:^{
                CHECK(!browser.webView && !second.webView && !third.webView && !private.webView);
                NSDictionary *saved = Snapshot();
                CHECK([saved[@"clean"] isEqual:@YES]);
                [NSApp.delegate application:NSApp openURLs:@[Request(@"/late").URL]];
                CHECK([Snapshot() isEqual:saved]);
                VeinTestMarkPassed();
            }];
        }];
        [NSApp terminate:nil];
        return;
    } else if ([phase isEqual:@"legacy"]) {
        CheckRestored(browser, tabs);
        CHECK(VeinBrowser.openBrowsers.count == 1 && [Snapshot()[@"version"] isEqual:@2]);
    } else if ([phase isEqual:@"interrupt"]) {
        CHECK([settings restoreOnStartup:NULL]);
        CheckRestored(browser, tabs);
        CheckWindows(browser, YES);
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
            CheckWindows(browser, YES);
            Interrupt(); // A second interruption must also require a decision.
        }
        WAIT(!Snapshot() && [browser isStartPage:browser.webView.URL]);
    } else if ([phase isEqual:@"reopen"]) {
        Seed(browser, tabs);
        // Rapid tab switches and interactive drags coalesce disk writes, then
        // persist the final selection and strip order once idle.
        NSString *home = NSProcessInfo.processInfo.environment[@"VEIN_TEST_HOME"];
        NSString *profile = [home stringByAppendingPathComponent:@"Library/Application Support/Vein/profile.plist"];
        NSArray *views = tabs.webViews;
        struct stat before, after;
        CHECK(stat(profile.fileSystemRepresentation, &before) == 0);
        for (int i = 0; i < 30; i++) [tabs selectWebView:views[i % 3]];
        [tabs selectWebView:views[0]];
        CHECK(stat(profile.fileSystemRepresentation, &after) == 0 && before.st_ino == after.st_ino);
        WAIT([Snapshot()[@"windows"][0][@"selected"] isEqual:@0]);
        CHECK(stat(profile.fileSystemRepresentation, &after) == 0 && before.st_ino != after.st_ino);

        before = after;
        [tabs setValue:@YES forKey:@"dragging"];
        for (int i = 0; i < 6; i++) [tabs moveWebView:views[0] toIndex:(i % 2) + 1];
        [tabs moveWebView:views[0] toIndex:2];
        [tabs selectWebView:views[0]];
        NSDate *hold = [NSDate dateWithTimeIntervalSinceNow:0.35];
        while (hold.timeIntervalSinceNow > 0) {
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
        CHECK(stat(profile.fileSystemRepresentation, &after) == 0 && before.st_ino == after.st_ino);
        [tabs setValue:@NO forKey:@"dragging"];
        CHECK(stat(profile.fileSystemRepresentation, &after) == 0 && before.st_ino == after.st_ino);
        WAIT([[Snapshot()[@"windows"][0][@"tabs"] lastObject] isEqual:Request(@"/three").URL.absoluteString] &&
             [Snapshot()[@"windows"][0][@"selected"] isEqual:@2]);
        // Restore Seed's order and selection for the reopen checks below.
        [tabs moveWebView:views[0] toIndex:0];
        [tabs selectWebView:views[2]];
        WAIT([[Snapshot()[@"windows"][0][@"tabs"] firstObject] isEqual:Request(@"/three").URL.absoluteString] &&
             [Snapshot()[@"windows"][0][@"selected"] isEqual:@2]);

        views = tabs.webViews;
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
        CHECK(Saved(@"/one") && Saved(@"/other"));
        VeinTestMarkPassed();
        [NSApp terminate:nil];
        return;
    } else {
        CHECK([phase isEqual:@"fresh"]);
        WAIT([browser isStartPage:browser.webView.URL] && !browser.webView.loading);
        CHECK(tabs.webViews.count == 1 && !Snapshot() && !browser.window.attachedSheet);
    }
    VeinTestPass(browser);
}
