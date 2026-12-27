#import "TestApp.h"
#import "Bookmarks.h"
#import "ClearData.h"
#import "Profile.h"
#import "Session.h"
#import "Tabs.h"
#import <sys/stat.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Clear data assertion failed on line %d\n", __LINE__); exit(1); \
} } while (0)

static void Wait(int line, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15];
    while (!ready()) {
        if (deadline.timeIntervalSinceNow < 0) {
            fprintf(stderr, "Clear data timed out on line %d\n", line);
            exit(1);
        }
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}
#define WAIT(condition) Wait(__LINE__, ^BOOL { return (condition); })

static id Record(NSString *key) {
    NSError *error;
    id value = [NSClassFromString(@"VeinProfile") objectForKey:key error:&error];
    CHECK(!error);
    return value;
}

static id JS(WKWebView *view, NSString *script) {
    __block id value;
    __block BOOL done = NO;
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        CHECK(!error);
        value = result;
        done = YES;
    }];
    WAIT(done);
    return value;
}

static void Visit(WKWebView *view, NSString *url) {
    WAIT(!view.loading);
    [view loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
    WAIT(!view.loading && [view.URL.absoluteString isEqual:url]);
    WAIT([view.title isEqual:@"Ready"]);
}

static void CheckSession(WKWebView *view, BOOL signedIn) {
    CHECK([JS(view, @"document.cookie.includes('session=')") boolValue] == signedIn);
    CHECK([JS(view, @"localStorage.getItem('account') !== null") boolValue] == signedIn);
}

static id Find(NSView *view, Class type, NSString *text) {
    if ([view isKindOfClass:type]) {
        if (!text) return view;
        if (type == NSButton.class && [[(NSButton *)view title] isEqual:text]) return view;
        if (type == NSTextField.class && [[(NSTextField *)view stringValue] containsString:text]) return view;
    }
    for (NSView *child in view.subviews) {
        id match = Find(child, type, text);
        if (match) return match;
    }
    return nil;
}

static void Click(NSWindow *sheet, NSString *title) {
    NSButton *button = Find(sheet.contentView, NSButton.class, title);
    CHECK(button.enabled);
    [button performClick:nil];
}

// Exercise the same chooser, confirmation and status sheets as the menu.
static void Clear(VeinBrowser *browser, NSArray *categories, NSString *site, BOOL cancel, NSString *failure) {
    VeinClearData *feature = [browser featureOfClass:NSClassFromString(@"VeinClearData")];
    [feature showClearData:nil];
    NSWindow *window = browser.window;
    WAIT(Find(window.attachedSheet.contentView, NSPopUpButton.class, nil) != nil);
    NSWindow *chooser = window.attachedSheet;
    if (!site && !categories.count) {
        Click(chooser, @"Cancel");
        WAIT(!window.attachedSheet && [feature validateMenuItem:[NSMenuItem new]]);
        return;
    }
    for (NSString *name in categories) Click(chooser, name);
    if (site) {
        NSPopUpButton *popup = Find(chooser.contentView, NSPopUpButton.class, nil);
        [popup selectItemWithTitle:site];
        CHECK([popup.titleOfSelectedItem isEqual:site]);
        [popup sendAction:popup.action to:popup.target];
    }
    Click(chooser, site ? @"Reset Site…" : @"Clear Selected…");
    WAIT(window.attachedSheet && window.attachedSheet != chooser);
    NSWindow *confirmation = window.attachedSheet;
    if (site || [categories containsObject:@"Cookies and site storage"]) {
        CHECK(Find(confirmation.contentView, NSTextField.class, @"sign you out"));
    }
    if (site) CHECK(Find(confirmation.contentView, NSTextField.class, site));
    __block BOOL protected = NO;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    id observer = [center addObserverForName:NSWindowWillBeginSheetNotification object:window
        queue:nil usingBlock:^(NSNotification *note) {
            if ([feature windowShouldClose]) return;
            CHECK([NSApp.delegate applicationShouldTerminate:NSApp] == NSTerminateCancel);
            protected = YES;
        }];
    Click(confirmation, cancel ? @"Cancel" : site ? @"Reset Site" : @"Clear Data");
    if (!cancel) {
        WAIT(window.attachedSheet != confirmation);
        WAIT(Find(window.attachedSheet.contentView, NSButton.class, @"OK") != nil);
        // Permissions-only changes are synchronous and may finish before AppKit presents a sheet.
        if (site || ![categories isEqual:@[@"Site permissions"]]) CHECK(protected);
        CHECK([feature windowShouldClose]);
        NSView *result = window.attachedSheet.contentView;
        if (failure) {
            CHECK(Find(result, NSTextField.class, @"still needs attention"));
            CHECK(Find(result, NSTextField.class, failure));
            CHECK(!Find(result, NSTextField.class, @"Cached images and files"));
        } else {
            if (!Find(result, NSTextField.class, @"Browsing data cleared")) {
                for (NSString *label in @[@"Cookies and site storage", @"Cached images and files",
                                         @"Site permissions", @"Browsing history", @"Session recovery"]) {
                    if (Find(result, NSTextField.class, label)) fprintf(stderr, "Residual category %s\n", label.UTF8String);
                }
                exit(1);
            }
        }
        Click(window.attachedSheet, @"OK");
    }
    [center removeObserver:observer];
    WAIT(!window.attachedSheet);
    WAIT([feature validateMenuItem:[NSMenuItem new]]);
}

// Exercise WebKit's completion-without-deletion case deterministically.
// The real chooser, confirmation and result are covered above.
@interface VeinClearData (ResetTest)
- (void)confirm:(NSString *)site store:(WKWebsiteDataStore *)store;
@end

@interface CacheRecord : NSObject
@property(nonatomic, copy) NSString *displayName;
@end

@implementation CacheRecord
- (NSSet *)dataTypes { return [NSSet setWithObject:WKWebsiteDataTypeDiskCache]; }
@end

@interface CacheStore : NSObject
@property(nonatomic) CacheRecord *selected;
@property(nonatomic) BOOL retained;
@property(nonatomic) NSUInteger removals;
@end

@implementation CacheStore
- (BOOL)isPersistent { return YES; }

- (void)fetchDataRecordsOfTypes:(NSSet *)types completionHandler:(void (^)(NSArray *))done {
    CHECK([types containsObject:WKWebsiteDataTypeDiskCache]);
    CacheRecord *unrelated = [CacheRecord new];
    unrelated.displayName = @"other.invalid";
    done(self.removals < 2 || self.retained ? @[unrelated, self.selected] : @[unrelated]);
}

- (void)removeDataOfTypes:(NSSet *)types forDataRecords:(NSArray *)records completionHandler:(dispatch_block_t)done {
    CHECK([records isEqual:@[self.selected]]);
    CHECK(++self.removals <= 2);
    if (self.removals == 2) CHECK([types isEqual:[NSSet setWithObject:WKWebsiteDataTypeDiskCache]]);
    done();
}
@end

static void CheckCacheRetry(VeinBrowser *browser, BOOL retained) {
    VeinClearData *feature = [browser featureOfClass:NSClassFromString(@"VeinClearData")];
    CacheStore *store = [CacheStore new];
    store.selected = [CacheRecord new];
    store.selected.displayName = @"selected.invalid";
    store.retained = retained;
    NSWindow *window = browser.window;
    [feature confirm:store.selected.displayName store:(id)store];
    WAIT(Find(window.attachedSheet.contentView, NSButton.class, @"Reset Site") != nil);
    Click(window.attachedSheet, @"Reset Site");
    WAIT(Find(window.attachedSheet.contentView, NSButton.class, @"OK") != nil);
    CHECK(store.removals == 2);
    NSView *result = window.attachedSheet.contentView;
    if (retained) {
        CHECK(Find(result, NSTextField.class, @"still needs attention"));
        CHECK(Find(result, NSTextField.class, @"Cached images and files"));
        CHECK(!Find(result, NSTextField.class, @"Cookies and site storage"));
        CHECK(!Find(result, NSTextField.class, @"Site permissions"));
    } else {
        CHECK(Find(result, NSTextField.class, @"Browsing data cleared"));
    }
    Click(window.attachedSheet, @"OK");
    WAIT(!window.attachedSheet);
}

void VeinTest(VeinBrowser *browser) {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *phase = env[@"CLEAR_PHASE"];
    NSString *first = env[@"VEIN_FIXTURE_URL"];
    CHECK([first hasPrefix:@"http://127.0.0.1:"]);
    NSString *second = [first stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"];
    NSString *home = env[@"VEIN_TEST_HOME"];
    CHECK([home isEqual:env[@"CFFIXED_USER_HOME"]] && [home isEqual:env[@"HOME"]]);
    NSString *directory = [home stringByAppendingPathComponent:@"Library/Application Support/Vein"];
    NSString *file = [home stringByAppendingPathComponent:@"download.txt"];
    NSString *bookmarks = @"bookmarks.items.v1";
    NSString *savedID = [home stringByAppendingPathComponent:@"bookmark-id"];
    NSString *identifier = [NSString stringWithContentsOfFile:savedID encoding:NSUTF8StringEncoding error:NULL];
    NSArray *bookmark = @[@{@"title": @"Ready", @"url": second, @"parent": @"", @"id": identifier ?: @""}];
    NSString *permissions = @"permissions.media";
    NSString *left = @"https://127.0.0.1", *right = @"https://localhost";
    NSDictionary *grant = @{@"camera": @YES};
    NSDictionary *both = @{left: grant, right: grant};
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    VeinSession *session = [browser featureOfClass:NSClassFromString(@"VeinSession")];
    WKWebView *view = browser.webView;
    CHECK(view.configuration.websiteDataStore.identifier && tabs && session);
    if (![phase isEqual:@"clear"]) {
        WAIT(!view.loading && [browser isStartPage:view.URL]);
    }
    if ([phase isEqual:@"seed"]) {
        VeinClearData *feature = [browser featureOfClass:NSClassFromString(@"VeinClearData")];
        NSMenuItem *item = [NSMenuItem new];
        CHECK([feature validateMenuItem:item]);
        [browser.window miniaturize:nil];
        WAIT(browser.window.miniaturized);
        CHECK(![feature validateMenuItem:item]);
        [browser.window deminiaturize:nil];
        WAIT(!browser.window.miniaturized && browser.window.visible);
        CHECK([feature validateMenuItem:item]);
        Class profile = NSClassFromString(@"VeinProfile");
        CHECK([NSClassFromString(@"VeinSession") setRestoreOnStartup:YES error:NULL]);
        CHECK([profile setObject:both forKey:permissions error:NULL]);
        CHECK([@"keep" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        Visit(view, second);
        JS(view, @"document.cookie='session=kept; Max-Age=3600'; localStorage.account='kept'");
        CheckSession(view, YES);
        VeinBookmarks *saved = [browser featureOfClass:NSClassFromString(@"VeinBookmarks")];
        [saved bookmarkPage:nil];
        WAIT(Find(browser.window.attachedSheet.contentView, NSButton.class, @"Save") != nil);
        Click(browser.window.attachedSheet, @"Save");
        WAIT(!browser.window.attachedSheet);
        NSArray *rows = Record(bookmarks);
        NSString *key = rows.firstObject[@"id"];
        CHECK(key.length && [key writeToFile:savedID atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        CHECK(([rows isEqual:@[@{@"title": @"Ready", @"url": second, @"parent": @"", @"id": key}]]));
        CHECK(Record(@"session.snapshot"));
        // Quit with the window still open for the restore phase.
        VeinTestMarkPassed();
        [NSApp terminate:nil];
        return;
    } else if ([phase isEqual:@"clear"]) {
        // Exercise deletion in the window recovered by the real startup path.
        WAIT(!view.loading && [view.URL.absoluteString isEqual:second] && [view.title isEqual:@"Ready"]);
        CheckSession(view, YES);
        CHECK([Record(bookmarks) isEqual:bookmark] && [Record(permissions) isEqual:both]);
        id version = JS(view, @"window.version");
        Visit(view, [second stringByAppendingString:@"cached"]);
        CHECK([JS(view, @"window.version") isEqual:version]);
        @autoreleasepool {
            WKWebView *other = [tabs openRequest:nil background:NO];
            Visit(other, [first stringByAppendingString:@"#VeinHistoryTrace21"]);
            JS(other, @"document.cookie='session=VeinSiteTrace21; Max-Age=3600'; localStorage.account='VeinSiteTrace21'");
            CheckSession(other, YES);
            Clear(browser, @[@"Browsing history"], @"127.0.0.1", YES, nil);
            CheckSession(other, YES);
            CHECK([Record(permissions) isEqual:both]);
            [tabs closeWebView:other];
        }
        WAIT(session.canReopenClosedTab && Record(@"session.snapshot") && [Record(@"history.visits") count] >= 3);
        NSArray *history = Record(@"history.visits");
        CHECK([[history valueForKey:@"url"] containsObject:[first stringByAppendingString:@"#VeinHistoryTrace21"]]);

        Clear(browser, @[], nil, YES, nil);
        Clear(browser, @[@"Browsing history", @"Site permissions"], nil, YES, nil);
        CHECK([Record(permissions) isEqual:both] && [Record(@"history.visits") isEqual:history]);
        CHECK(session.canReopenClosedTab);
        Clear(browser, @[@"Browsing history"], @"127.0.0.1", NO, nil);
        CHECK(([Record(permissions) isEqual:@{right: grant}]));
        CHECK([Record(@"history.visits") isEqual:history] && session.canReopenClosedTab);
        CheckSession(view, YES);

        // A failed profile write must not prevent independent cache deletion.
        CHECK(chmod(directory.fileSystemRepresentation, 0500) == 0);
        Clear(browser, @[@"Site permissions", @"Cached images and files"], nil, NO, @"Site permissions");
        Clear(browser, @[@"Browsing history"], nil, NO, @"Session recovery");
        CHECK([Record(@"history.visits") isEqual:history] && session.canReopenClosedTab);
        CHECK(chmod(directory.fileSystemRepresentation, 0700) == 0);
        CHECK(([Record(permissions) isEqual:@{right: grant}]));
        Visit(view, [second stringByAppendingString:@"check"]);
        CHECK(![JS(view, @"window.version") isEqual:version]);
        CheckSession(view, YES);

        Clear(browser, @[@"Browsing history"], nil, NO, nil);
        CHECK(!Record(@"history.visits") && !Record(@"session.snapshot") && !session.canReopenClosedTab);
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
        if (@available(macOS 26.0, *)) {
            __block BOOL checked = NO;
            [view.configuration.websiteDataStore fetchDataRecordsOfTypes:
                [NSSet setWithObject:WKWebsiteDataTypeScreenTime] completionHandler:^(NSArray *records) {
                    CHECK(!records.count);
                    checked = YES;
                }];
            WAIT(checked);
        }
#endif
    } else {
        CHECK([Record(bookmarks) isEqual:bookmark]);
        CHECK([[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL] isEqual:@"keep"]);
        if ([phase isEqual:@"restart"]) {
            CHECK(!Record(@"history.visits") && !Record(@"session.snapshot") && !session.canReopenClosedTab);
            CHECK(([Record(permissions) isEqual:@{right: grant}]));
            CHECK([NSClassFromString(@"VeinSession") setRestoreOnStartup:NO error:NULL]);
            Visit(view, first);
            CheckSession(view, NO);
            Visit(view, second);
            CheckSession(view, YES);
            Clear(browser, @[@"Site permissions"], nil, NO, nil);
            CheckSession(view, YES);
            CHECK([NSClassFromString(@"VeinProfile") setObject:JS(view, @"window.version")
                forKey:@"test.cacheVersion" error:NULL]);
            Clear(browser, @[@"Cookies and site storage", @"Cached images and files"], nil, NO, nil);
            CHECK([Record(@"history.visits") count] >= 2);
        } else {
            CHECK([phase isEqual:@"verify"] && [Record(permissions) count] == 0);
            CHECK([Record(@"history.visits") count] >= 2);
            Visit(view, second);
            CheckSession(view, NO);
            CHECK(![JS(view, @"window.version") isEqual:Record(@"test.cacheVersion")]);

            // A grant without WebKit data is scoped to one host. WebKit
            // domains include related grants, even on other ports.
            NSDictionary *grants = @{@"https://team.invalid": grant,
                                     @"https://chat.team.invalid": grant,
                                     @"https://meet.localhost:8443": grant};
            CHECK([NSClassFromString(@"VeinProfile") setObject:grants forKey:permissions error:NULL]);
            Clear(browser, @[], @"team.invalid", NO, nil);
            CHECK(!Record(permissions)[@"https://team.invalid"] && [Record(permissions) count] == 2);
            JS(view, @"document.cookie='session=reset; Max-Age=3600'");
            Clear(browser, @[], @"localhost", NO, nil);
            CheckCacheRetry(browser, NO);
            CheckCacheRetry(browser, YES);
            CHECK(([Record(permissions) isEqual:@{@"https://chat.team.invalid": grant}]));

            // The window is still interactive while WebKit enumerates sites.
            VeinClearData *feature = [browser featureOfClass:NSClassFromString(@"VeinClearData")];
            [browser focusAddress];
            NSTextField *address = browser.addressField;
            [address.currentEditor selectAll:nil];
            [address.currentEditor insertText:@"unfinished"];
            [feature showClearData:nil];
            CHECK(![feature validateMenuItem:[NSMenuItem new]]);
            [address.currentEditor insertText:@" address"];
            WAIT(Find(browser.window.attachedSheet.contentView, NSPopUpButton.class, nil) != nil);
            Click(browser.window.attachedSheet, @"Cancel");
            WAIT(!browser.window.attachedSheet && [feature validateMenuItem:[NSMenuItem new]]);
            CHECK([address.currentEditor.string isEqual:@"unfinished address"]);
        }
    }
    VeinTestPass(browser);
}
