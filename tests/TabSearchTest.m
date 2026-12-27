#import "TestApp.h"
#import "Private.h"
#import "Profile.h"
#import "Tabs.h"

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Tab search assertion on line %d\n", __LINE__); exit(1); \
} } while (0)
#define WAIT(condition) do { \
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10]; \
    while (!(condition)) { \
        CHECK(deadline.timeIntervalSinceNow > 0); \
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; \
    } \
} while (0)

static NSEvent *Key(NSWindow *window, NSString *key, NSEventModifierFlags flags, unsigned short code) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
        context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:code];
}

static id Find(NSView *root, Class cls, NSString *label) {
    if ([root isKindOfClass:cls] && [root.accessibilityLabel isEqual:label]) return root;
    for (NSView *child in root.subviews) {
        id match = Find(child, cls, label);
        if (match) return match;
    }
    return nil;
}

static void Activate(VeinBrowser *browser) {
    NSWindow *window = browser.window;
    [window makeKeyAndOrderFront:nil];
    if (!window.mainWindow) {
        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification object:window];
    }
}

static NSString *announcement;

static NSWindow *Open(VeinBrowser *browser) {
    NSWindow *window = browser.window;
    Activate(browser);
    NSMenuItem *item = [NSApp.windowsMenu itemWithTitle:@"Search Tabs…"];
    CHECK(item && [item.keyEquivalent isEqual:@"A"]);
    announcement = nil;
    CHECK([NSApp.mainMenu performKeyEquivalent:Key(window, @"A", NSEventModifierFlagCommand |
                                                    NSEventModifierFlagShift, 0)]);
    WAIT(window.attachedSheet);
    NSWindow *sheet = window.attachedSheet;
    NSTextField *query = Find(sheet.contentView, NSTextField.class, @"Search tabs");
    WAIT(query.currentEditor);
    // A background launch may have no key window, as in the menu harness.
    if (!sheet.keyWindow) {
        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeKeyNotification object:sheet];
    }
    CHECK(!query.stringValue.length && Find(sheet.contentView, NSTableView.class, @"Open tabs"));
    return sheet;
}

// Capture the AppKit announcement request without needing VoiceOver or audio.
static void Record(id element, NSString *name, NSDictionary *info) {
    if ([name isEqual:NSAccessibilityAnnouncementRequestedNotification] && [element isKindOfClass:NSPanel.class]) {
        announcement = info[NSAccessibilityAnnouncementKey];
    }
    NSAccessibilityPostNotificationWithUserInfo(element, name, info);
}
__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement, *original; } hook =
    { (const void *)Record, (const void *)NSAccessibilityPostNotificationWithUserInfo };

static VeinTabs *Tabs(VeinBrowser *browser) {
    return [browser featureOfClass:VeinTabs.class];
}

static NSURL *URL(NSString *path) {
    NSString *base = NSProcessInfo.processInfo.environment[@"VEIN_FIXTURE_URL"];
    CHECK([base hasPrefix:@"http://127.0.0.1:"]);
    return [NSURL URLWithString:[base stringByAppendingString:path]];
}

static void LoadAt(WKWebView *view, NSString *path, int line) {
    WAIT(!view.loading);
    NSURL *url = URL(path);
    CHECK([view loadRequest:[NSURLRequest requestWithURL:url]]);
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:12];
    while (view.loading || ![view.URL isEqual:url] || ![view.title isEqual:@"Shared heading"]) {
        if (end.timeIntervalSinceNow <= 0) {
            fprintf(stderr, "Tab search load timeout from line %d (loading %d, URL match %d, title match %d)\n",
                    line, view.loading, [view.URL isEqual:url], [view.title isEqual:@"Shared heading"]);
            exit(1);
        }
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}
#define Load(view, path) LoadAt(view, path, __LINE__)

static NSArray *Visits(void) {
    NSError *error = nil;
    NSArray *visits = [VeinProfile objectForKey:@"history.visits" error:&error];
    CHECK(!error);
    return visits;
}

static NSTableView *Filter(NSWindow *sheet, NSString *text) {
    NSTextField *query = Find(sheet.contentView, NSTextField.class, @"Search tabs");
    CHECK(query.currentEditor);
    [query.currentEditor selectAll:nil];
    if (text.length) [query.currentEditor insertText:text];
    else [query.currentEditor deleteBackward:nil];
    return Find(sheet.contentView, NSTableView.class, @"Open tabs");
}

static NSString *Cell(NSTableView *table, NSInteger row, NSInteger column) {
    CHECK(row >= 0 && row < table.numberOfRows);
    return [table.dataSource tableView:table objectValueForTableColumn:table.tableColumns[column] row:row];
}

static void Arrow(NSWindow *sheet, BOOL down) {
    unichar key = down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey;
    announcement = nil;
    [sheet sendEvent:Key(sheet, [NSString stringWithCharacters:&key length:1],
                         NSEventModifierFlagFunction | NSEventModifierFlagNumericPad, down ? 125 : 126)];
}

static void Escape(VeinBrowser *browser) {
    NSWindow *sheet = browser.window.attachedSheet;
    CHECK([sheet performKeyEquivalent:Key(sheet, @"\e", 0, 53)]);
    WAIT(!browser.window.attachedSheet);
}

static void CheckPrivate(VeinBrowser *browser) {
    NSURLRequest *request = [NSURLRequest requestWithURL:URL(@"private-c")];
    WKWebView *target = [Tabs(browser) openRequest:request background:YES];
    WAIT(!target.loading && [target.title isEqual:@"Shared heading"]);
    WKBackForwardListItem *item = target.backForwardList.currentItem;
    NSArray *before = Visits();
    NSWindow *sheet = Open(browser);
    NSTableView *table = Filter(sheet, @"heading");
    CHECK(table.numberOfRows == 2 && [Cell(table, 0, 2) hasSuffix:@"/private-a"]);
    CHECK([Cell(table, 1, 2) hasSuffix:@"/private-c"]);
    Filter(sheet, @"private-b");
    CHECK(!table.numberOfRows);
    Filter(sheet, @"page-");
    CHECK(!table.numberOfRows);
    Filter(sheet, @"private-query-79");
    Escape(browser);
    sheet = Open(browser);
    Arrow(sheet, YES);
    [sheet sendEvent:Key(sheet, @"\r", 0, 36)];
    WAIT(!browser.window.attachedSheet && browser.webView == target && browser.window.firstResponder == target);
    CHECK(target.backForwardList.currentItem == item && [before isEqual:Visits()]);
}

static void CheckKeyboard(VeinBrowser *browser, VeinBrowser *other) {
    Activate(browser);
    [browser focusAddress];
    NSTextField *address = browser.addressField;
    [address.currentEditor insertText:@"draft"];
    address.currentEditor.selectedRange = NSMakeRange(1, 3);
    WKWebView *original = browser.webView;
    NSWindow *sheet = Open(browser);
    NSTableView *table = Find(sheet.contentView, NSTableView.class, @"Open tabs");
    CHECK(table.numberOfRows == 30 && table.selectedRow == 0);
    CHECK([announcement containsString:@"1 of 30"] && [announcement containsString:Cell(table, 0, 2)]);
    CHECK([Cell(table, 0, 0) containsString:@"This Window"]);
    CHECK([Cell(table, 15, 0) containsString:@"Window 2"]);
    for (int i = 0; i < 30; i++) {
        CHECK([Cell(table, i, 1) isEqual:@"Shared heading"]);
        NSString *path = [NSString stringWithFormat:@"page-%d", i];
        CHECK([Cell(table, i, 2) isEqual:URL(path).absoluteString]);
    }
    Filter(sheet, @"private-");
    CHECK(!table.numberOfRows);
    Filter(sheet, @"tab-query-79");
    CHECK(!table.numberOfRows);
    Filter(sheet, @"HEAdinG");
    CHECK(table.numberOfRows == 30);
    Arrow(sheet, YES);
    CHECK(table.selectedRow == 1 && [announcement containsString:@"2 of 30"]);
    CHECK([announcement containsString:Cell(table, 1, 0)] && [announcement containsString:@"Shared heading"]);
    CHECK([announcement containsString:Cell(table, 1, 2)]);
    Arrow(sheet, NO);
    CHECK(table.selectedRow == 0 && [announcement containsString:@"1 of 30"]);
    [sheet sendEvent:Key(sheet, @"\t", 0, 48)];
    CHECK(sheet.firstResponder == table);
    Escape(browser);
    WAIT(address.currentEditor);
    CHECK([address.currentEditor.string isEqual:@"draft"] && browser.webView == original);
    CHECK(NSEqualRanges(address.currentEditor.selectedRange, NSMakeRange(1, 3)));

    NSArray *before = Visits();
    CHECK(before.count == 30);
    WKWebView *target = Tabs(other).webViews.lastObject;
    WKBackForwardListItem *item = target.backForwardList.currentItem;
    sheet = Open(browser);
    table = Filter(sheet, @"/PAGE-2");
    CHECK(table.numberOfRows == 11);
    for (int i = 0; i < 10; i++) Arrow(sheet, YES);
    CHECK(table.selectedRow == 10 && [Cell(table, 10, 2) hasSuffix:@"/page-29"]);
    CHECK(browser.webView == original && other.webView != target);
    [sheet sendEvent:Key(sheet, @"\r", 0, 36)];
    WAIT(!browser.window.attachedSheet && other.webView == target);
    WAIT(other.window.firstResponder == target);
    CHECK(browser.webView == original && target.backForwardList.currentItem == item);
    CHECK([before isEqual:Visits()] && !target.loading);
}

static void CheckChanges(VeinBrowser *browser, VeinBrowser *other) {
    NSWindow *sheet = Open(browser);
    NSTableView *table = Filter(sheet, @"page-1");
    CHECK(table.numberOfRows == 11);
    VeinTabs *tabs = Tabs(browser);
    WKWebView *view = tabs.webViews[1];
    [tabs moveWebView:view toIndex:14];
    WAIT(table.selectedRow == 5);
    CHECK([Cell(table, 5, 2) hasSuffix:@"/page-1"]);
    [view evaluateJavaScript:@"document.title = 'Renamed'" completionHandler:nil];
    WAIT([Cell(table, 5, 1) isEqual:@"Renamed"]);
    Filter(sheet, @"renamed");
    CHECK(table.numberOfRows == 1);
    Filter(sheet, @"page-1");
    [tabs moveWebView:view toIndex:1];
    Filter(sheet, @"page-");
    Arrow(sheet, YES);
    CHECK([Cell(table, table.selectedRow, 2) hasSuffix:@"/page-1"]);
    Load(view, @"changed");
    WAIT(table.numberOfRows == 29 && table.selectedRow == -1);
    [sheet sendEvent:Key(sheet, @"\r", 0, 36)];
    CHECK(browser.window.attachedSheet == sheet);
    Filter(sheet, @"changed");
    CHECK(table.numberOfRows == 1 && [Cell(table, 0, 2) hasSuffix:@"/changed"]);
    Filter(sheet, @"");
    Arrow(sheet, YES);
    [tabs closeWebViewWithoutConfirmation:view];
    WAIT(table.numberOfRows == 29 && table.selectedRow == -1);
    [sheet sendEvent:Key(sheet, @"\r", 0, 36)];
    CHECK(browser.window.attachedSheet == sheet);
    Filter(sheet, @"page-29");
    CHECK(table.numberOfRows == 1 && table.selectedRow == 0);
    [other.window close];
    WAIT(!table.numberOfRows && table.selectedRow == -1);
    Escape(browser);

    // Close the target during dismissal, before the queued switch.
    WKWebView *original = browser.webView;
    sheet = Open(browser);
    Filter(sheet, @"page-14");
    [sheet sendEvent:Key(sheet, @"\r", 0, 36)];
    [tabs closeWebViewWithoutConfirmation:tabs.webViews.lastObject];
    WAIT(!browser.window.attachedSheet);
    CHECK(browser.webView == original);
}

// Supply a saved address without making a request or loading a placeholder.
@interface SavedTab : NSObject <VeinFeature>
@property(nonatomic, weak) WKWebView *view;
@property(nonatomic) NSUInteger lookups;
@end

@implementation SavedTab
VEIN_FEATURE(SavedTab)
- (instancetype)initWithBrowser:(VeinBrowser *)browser { return [super init]; }
- (NSURL *)deferredURLForWebView:(WKWebView *)view {
    self.lookups++;
    return view == self.view ? URL(@"saved") : nil;
}
@end

static void CheckDeferred(VeinBrowser *browser) {
    NSWindow *sheet = Open(browser);
    VeinTabs *tabs = Tabs(browser);
    SavedTab *saved = [browser featureOfClass:SavedTab.class];
    // Filtering must reuse the in-memory snapshot without rescanning tab features.
    saved.lookups = 0;
    NSTableView *table = Filter(sheet, @"page-");
    CHECK(table.numberOfRows > 0);
    Filter(sheet, @"page-1");
    Filter(sheet, @"saved");
    CHECK(!table.numberOfRows && saved.lookups == 0);

    // Rapid background title KVO bursts must coalesce into a single snapshot rebuild.
    Filter(sheet, @"");
    NSArray<WKWebView *> *all = tabs.webViews;
    saved.lookups = 0;
    for (int i = 0; i < 20; i++) {
        WKWebView *v = all[i % all.count];
        [v willChangeValueForKey:@"title"];
        [v didChangeValueForKey:@"title"];
    }
    __block BOOL coalesced = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ coalesced = YES; });
    WAIT(coalesced);
    CHECK(saved.lookups > 0 && saved.lookups <= all.count);

    Filter(sheet, @"saved");
    CHECK(!table.numberOfRows);
    WKWebView *view = [tabs openWithConfiguration:browser.webView.configuration background:YES];
    saved.view = view;
    [NSNotificationCenter.defaultCenter postNotificationName:VeinTabsDidChangeNotification object:tabs];
    WAIT(table.numberOfRows == 1);
    CHECK([Cell(table, 0, 2) isEqual:URL(@"saved").absoluteString]);
    Escape(browser);
    CHECK(!view.URL && !view.loading && browser.webView != view);
    [tabs closeWebViewWithoutConfirmation:view];
}

void VeinTest(VeinBrowser *browser) {
    // Exercise menu availability before creating the larger fixture.
    Open(browser);
    Escape(browser);
    VeinBrowser *other = [VeinBrowser openRegularWindow];
    for (int i = 0; i < 30; i++) @autoreleasepool {
        VeinBrowser *owner = i < 15 ? browser : other;
        NSString *path = [NSString stringWithFormat:@"page-%d", i];
        if (i % 15) {
            NSURLRequest *request = [NSURLRequest requestWithURL:URL(path)];
            WKWebView *page = [Tabs(owner) openRequest:request background:YES];
            WAIT(!page.loading && [page.title isEqual:@"Shared heading"]);
        } else {
            Load(owner.webView, path);
        }
    }
    VeinBrowser *a = [VeinPrivate openWindow];
    Load(a.webView, @"private-a");
    VeinBrowser *b = [VeinPrivate openWindow];
    Load(b.webView, @"private-b");
    CheckPrivate(a);
    CheckKeyboard(browser, other);
    [a.window close];
    [b.window close];
    CheckChanges(browser, other);
    CheckDeferred(browser);
    VeinTestPass(browser);
}
