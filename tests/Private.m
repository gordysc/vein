#import "TestApp.h"
#import "Bookmarks.h"
#import "Menus.h"
#import "Navigation.h"
#import "Permissions.h"
#import "Private.h"
#import "Profile.h"
#import "Session.h"
#import "Tabs.h"
#import <objc/runtime.h>
#import <signal.h>

#define CHECK(...) do { if (!(__VA_ARGS__)) { fprintf(stderr, "Private assertion %d\n", __LINE__); exit(1); } } while (0)

#define waitUntil(ready) waitAt(__LINE__, ready)
static void waitAt(int line, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!ready()) {
        if (deadline.timeIntervalSinceNow < 0) {
            fprintf(stderr, "Private timeout on line %d\n", line);
            exit(1);
        }
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

static NSURL *site(NSString *path) {
    NSString *origin = NSProcessInfo.processInfo.environment[@"VEIN_FIXTURE_URL"];
    CHECK([origin hasPrefix:@"http://127.0.0.1:"]);
    return [NSURL URLWithString:[origin stringByAppendingString:path]];
}

static void visit(WKWebView *view, NSString *path) {
    if (view.loading) waitUntil(^BOOL{ return !view.loading; });
    NSURL *url = site(path);
    [view loadRequest:[NSURLRequest requestWithURL:url]];
    waitUntil(^BOOL{ return !view.loading && [view.URL isEqual:url]; });
}

static id run(WKWebView *view, NSString *script) {
    __block id result;
    __block BOOL finished = NO;
    [view callAsyncJavaScript:script arguments:@{} inFrame:nil inContentWorld:WKContentWorld.pageWorld
            completionHandler:^(id value, NSError *error) {
        CHECK(!error);
        result = value;
        finished = YES;
    }];
    waitUntil(^BOOL{ return finished; });
    return result;
}

static void checkState(WKWebView *view, NSString *login, NSString *storage) {
    CHECK([run(view, @"return [login, localStorage.test || 'empty']") isEqual:@[login, storage]]);
}

static NSButton *button(NSView *parent, NSString *title) {
    if ([parent isKindOfClass:NSButton.class] && [((NSButton *)parent).title isEqual:title]) return (id)parent;
    for (NSView *view in parent.subviews) {
        NSButton *match = button(view, title);
        if (match) return match;
    }
    return nil;
}

static VeinBrowser *newPrivateWindow(void) {
    VeinBrowser *browser = [NSClassFromString(@"VeinPrivate") openWindow];
    CHECK(browser.privateBrowsing && !browser.window.restorable);
    CHECK([browser.window.title containsString:@"Private"]);
    CHECK(!browser.webView.configuration.websiteDataStore.persistent);
    CHECK([button(browser.trailingControls, @"Private").accessibilityLabel containsString:@"Private"]);
    VeinPermissions *permissions = [browser featureOfClass:NSClassFromString(@"VeinPermissions")];
    CHECK(permissions && ![permissions validateMenuItem:[NSMenuItem new]]);
    return browser;
}

static NSArray *downloads(VeinBrowser *browser) {
    id transfers = [browser featureOfClass:NSClassFromString(@"VeinTransfers")];
    CHECK(transfers);
    return [transfers valueForKey:@"items"];
}

// Replace only the save panel. Exercise the real export command with
// history, session data and private tabs present in the running app.
@interface ExportPanel : NSObject
@property NSString *message;
@property NSString *nameFieldStringValue;
@property BOOL extensionHidden;
@property NSArray *allowedContentTypes;
@property NSURL *URL;
@end

@implementation ExportPanel
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))done {
    NSString *home = NSProcessInfo.processInfo.environment[@"VEIN_TEST_HOME"];
    self.URL = [NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"export.html"]];
    done(NSModalResponseOK);
}
@end

static void exportBookmark(VeinBrowser *browser) {
    class_replaceMethod(object_getClass(NSSavePanel.class), @selector(savePanel),
        imp_implementationWithBlock(^id(id cls) { return [ExportPanel new]; }), "@@:");
    NSMenu *menu = VeinMenu(browser, @"Bookmarks");
    NSInteger index = [menu indexOfItemWithTitle:@"Export Bookmarks…"];
    CHECK(index >= 0);
    [menu performActionForItemAtIndex:index];
}

static void saveBookmark(VeinBrowser *browser) {
    visit(browser.webView, @"VeinExport85");
    // Bookmarking reads the committed address after navigation's queued sync.
    VeinNavigation *navigation = [browser featureOfClass:NSClassFromString(@"VeinNavigation")];
    waitUntil(^BOOL{ return [navigation.visibleDocumentURL isEqual:site(@"VeinExport85")] &&
                            [browser.webView.title isEqual:@"VeinExport85"]; });
    VeinBookmarks *bookmarks = [browser featureOfClass:NSClassFromString(@"VeinBookmarks")];
    [bookmarks bookmarkPage:nil];
    NSButton *save = button(browser.window.attachedSheet.contentView, @"Save");
    CHECK(save.enabled);
    [save performClick:nil];
    waitUntil(^BOOL{ return !browser.window.attachedSheet; });
}

static void saveFile(VeinBrowser *browser, NSString *filename) {
    // Replace only the destination picker. WebKit saves the actual response.
    NSString *home = NSProcessInfo.processInfo.environment[@"VEIN_TEST_HOME"];
    NSURL *file = [NSURL fileURLWithPath:[home stringByAppendingPathComponent:filename]];
    class_replaceMethod(NSClassFromString(@"VeinTransfers"), @selector(chooseDestinationForName:source:completion:),
        imp_implementationWithBlock(^(id owner, NSString *name, NSString *source, void (^done)(NSURL *)) {
            CHECK([name isEqual:@"saved.txt"]);
            done(file);
        }), "v@:@@@?");
    [browser.webView loadRequest:[NSURLRequest requestWithURL:site(@"vein-private-22-visit/download")]];
    waitUntil(^BOOL{
        return [[downloads(browser).lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Completed"]
            && [NSFileManager.defaultManager fileExistsAtPath:file.path];
    });
    CHECK(downloads(browser).count == 1);
}

static void leavePrivateActivityOpen(VeinBrowser *browser, NSString *filename) {
    VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
    [tabs setPinned:YES forWebView:browser.webView];
    WKWebView *other = [tabs openRequest:nil background:NO];
    visit(other, @"vein-private-22-visit/active");
    saveFile(browser, filename);
    CHECK(tabs.webViews.count == 2 && [tabs isPinnedWebView:tabs.webViews.firstObject]);
}

static void testSession(VeinBrowser *normal) {
    CHECK(!normal.privateBrowsing && normal.webView.configuration.websiteDataStore.persistent);
    NSMenu *file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
    NSMenuItem *item = [file itemWithTitle:@"New Private Window"];
    CHECK(item);
    waitUntil(^BOOL{ return !normal.webView.loading; });

    NSEvent *shortcut = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagShift
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:normal.window.windowNumber
        context:nil characters:@"N" charactersIgnoringModifiers:@"N" isARepeat:NO keyCode:45];
    CHECK([NSApp.mainMenu performKeyEquivalent:shortcut]);
    VeinBrowser *first = nil;
    for (NSWindow *window in NSApp.windows) {
        VeinBrowser *candidate = window.windowController;
        if ([candidate isKindOfClass:NSClassFromString(@"VeinBrowser")] && candidate.privateBrowsing) first = candidate;
    }
    CHECK(first);
    WKWebsiteDataStore *store = first.webView.configuration.websiteDataStore;
    visit(first.webView, @"vein-private-22-visit/before");
    CHECK([NSClassFromString(@"VeinProfile") shutdownGrace] == 0);
    visit(normal.webView, @"VeinRegular85");
    CHECK([run(normal.webView, @"return (await fetch('/cached')).text()") isEqual:@"normal"]);
    visit(first.webView, @"vein-private-22-visit");
    CHECK([first.window.title hasPrefix:@"Private"]);
    checkState(first.webView, @"guest", @"empty");
    visit(first.webView, @"vein-private-22-visit/login");
    NSString *login = @"vein-private-22-login";
    NSString *storage = @"vein-private-22-storage";
    NSString *fetch = @"return (await fetch('/cached')).text()";
    CHECK([run(first.webView, fetch) isEqual:login]);
    // WebKit may skip its HTTP cache in private mode. Seed and read an
    // explicit Cache Storage entry so there is known data to isolate.
    CHECK([run(first.webView, @"const cache = await caches.open('vein-private-22-cache'); "
                               "await cache.add('/cached'); "
                               "return (await cache.match('/cached')).text()") isEqual:login]);

    VeinTabs *tabs = [first featureOfClass:NSClassFromString(@"VeinTabs")];
    WKWebView *tab = [tabs openRequest:nil background:NO];
    CHECK(tab.configuration.websiteDataStore == store);
    visit(tab, @"vein-private-22-visit/tab");
    checkState(tab, login, storage);
    run(tab, @"window.open('/vein-private-22-visit/popup', '_blank'); return true");
    waitUntil(^BOOL{
        return tabs.webViews.count == 3 && !first.webView.loading &&
               [first.webView.URL isEqual:site(@"vein-private-22-visit/popup")];
    });
    CHECK(first.webView.configuration.websiteDataStore == store);
    checkState(first.webView, login, storage);
    [tabs closeWebView:first.webView];
    waitUntil(^BOOL{ return tabs.webViews.count == 2; });
    VeinSession *session = [first featureOfClass:NSClassFromString(@"VeinSession")];
    CHECK(session && !session.canReopenClosedTab);

    VeinBrowser *second = newPrivateWindow();
    CHECK(second.webView.configuration.websiteDataStore == store);
    [first.window close];
    visit(second.webView, @"vein-private-22-visit/second");
    checkState(second.webView, login, storage);
    saveBookmark(second);
    saveFile(second, @"saved.txt");
    CHECK(downloads(normal).count == 0);
    [second.window close];

    // Keep references to the old session alive across an immediate reopen.
    VeinBrowser *fresh = newPrivateWindow();
    CHECK(fresh.webView.configuration.websiteDataStore != store);
    CHECK(downloads(fresh).count == 0 && downloads(normal).count == 0);
    visit(fresh.webView, @"vein-private-22-visit/reopen");
    checkState(fresh.webView, @"guest", @"empty");
    CHECK([run(fresh.webView, @"return await caches.has('vein-private-22-cache')") isEqual:@NO]);
    CHECK([run(fresh.webView, fetch) isEqual:@"guest"]);
    CHECK([run(normal.webView, @"return [localStorage.test, await (await fetch('/cached', "
                                "{cache:'no-store'})).text()]") isEqual:@[@"normal", @"normal"]]);
    VeinSession *normalSession = [normal featureOfClass:NSClassFromString(@"VeinSession")];
    CHECK(normalSession && !normalSession.canReopenClosedTab);
    visit(fresh.webView, @"vein-private-22-visit/login");
    leavePrivateActivityOpen(fresh, @"interrupted.txt");
    exportBookmark(fresh);
    raise(SIGKILL);
}

static void testRestart(VeinBrowser *normal, BOOL interrupted) {
    CHECK(!normal.privateBrowsing);
    if (interrupted) {
        waitUntil(^BOOL{ return button(normal.window.attachedSheet.contentView, @"Restore Tabs") != nil; });
        [button(normal.window.attachedSheet.contentView, @"Restore Tabs") performClick:nil];
    }
    waitUntil(^BOOL{ return !normal.webView.loading && [normal.webView.URL isEqual:site(@"VeinRegular85")]; });
    VeinTabs *tabs = [normal featureOfClass:NSClassFromString(@"VeinTabs")];
    CHECK(VeinBrowser.openBrowsers.count == 1 && tabs.webViews.count == 1);
    CHECK(tabs.pinnedCount == (interrupted ? 0 : 1));
    CHECK(!downloads(normal).count);
    NSArray *saved = [VeinProfile objectForKey:@"bookmarks.items.v1" error:NULL];
    CHECK(saved.count == 1 && [saved.firstObject[@"url"] isEqual:site(@"VeinExport85").absoluteString]);
    // Neither the server nor the page seeds credentials on this launch.
    checkState(normal.webView, @"normal", @"normal");
    __weak VeinBrowser *closedBrowser;
    __weak WKWebView *closedView;
    @autoreleasepool {
        VeinBrowser *fresh = newPrivateWindow();
        closedBrowser = fresh;
        closedView = fresh.webView;
        visit(fresh.webView, @"vein-private-22-visit/restart");
        checkState(fresh.webView, @"guest", @"empty");
        CHECK(!downloads(fresh).count);
        [fresh.window close];
    }
    waitUntil(^BOOL{ return !closedBrowser && !closedView; });
    if (interrupted) {
        CHECK([VeinSession setRestoreOnStartup:YES error:NULL]);
        // Leave both kinds of pin open. Only this regular one should return.
        [tabs setPinned:YES forWebView:normal.webView];
        CHECK([tabs isPinnedWebView:normal.webView]);
        VeinBrowser *private = newPrivateWindow();
        visit(private.webView, @"vein-private-22-visit/clean");
        leavePrivateActivityOpen(private, @"clean.txt");
        VeinTestMarkPassed();
        [NSApp terminate:nil];
        return;
    }
    VeinTestPass(normal);
}

void VeinTest(VeinBrowser *browser) {
    NSString *phase = NSProcessInfo.processInfo.environment[@"VEIN_PRIVATE_RESTART"];
    if (!phase) testSession(browser);
    else testRestart(browser, [phase isEqual:@"interrupted"]);
}
