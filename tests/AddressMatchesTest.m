#import "TestApp.h"
#import "Bookmarks.h"
#import "BookmarkCollection.h"
#import "History.h"
#import "Private.h"
#import "Profile.h"
#import "Search.h"
#import "Settings.h"
#import <objc/runtime.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Address matches check failed on line %d\n", __LINE__); exit(1); \
} } while (0)

// Intercept even unexpected navigations in this process. Nothing is forwarded.
static NSMutableArray<NSString *> *requests;
static WKNavigation *Capture(WKWebView *view, SEL action, NSURLRequest *request) {
    [requests addObject:request.URL.absoluteString];
    return [view loadHTMLString:@"<title>Fixture</title>" baseURL:nil];
}

static id Find(NSView *view, Class cls, NSString *name) {
    if ([view isKindOfClass:cls] && (!name || [view.accessibilityLabel isEqual:name] ||
        ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:name]))) return view;
    for (NSView *child in view.subviews) {
        id match = Find(child, cls, name);
        if (match) return match;
    }
    return nil;
}

static NSArray<NSButton *> *Rows(VeinBrowser *browser) {
    NSStackView *list = Find(browser.window.contentView, NSStackView.class, @"Local address matches");
    if (list) CHECK([list.accessibilityRole isEqual:NSAccessibilityGroupRole]);
    return list.hiddenOrHasHiddenAncestor ? @[] : list.arrangedSubviews;
}

static NSTextView *Edit(VeinBrowser *browser, NSString *text) {
    [browser focusAddress];
    NSTextView *editor = (NSTextView *)browser.addressField.currentEditor;
    CHECK(editor);
    [editor insertText:text replacementRange:editor.selectedRange];
    return editor;
}

static void Seed(void) {
    NSMutableArray *visits = [NSMutableArray array];
    for (int i = 0; i < 1000; i++) {
        NSString *url = [NSString stringWithFormat:@"http://127.0.0.1/page/%d", MIN(i, 998)];
        NSString *title = !i ? @"Oldest" : i == 999 ? @"Latest" : @"Article";
        [visits addObject:@{@"url": url, @"title": title, @"id": @(i).stringValue,
                            @"time": [NSDate dateWithTimeIntervalSince1970:i]}];
    }
    CHECK([VeinProfile setObject:visits forKey:@"history.visits" error:NULL]);
    NSArray *bookmarks = @[
        @{@"title": @"Saved café", @"url": @"http://127.0.0.1/page/998"},
        @{@"title": @"Saved page", @"url": @"http://127.0.0.1/page/extra"},
        @{@"title": @"Saved invalid", @"url": @"https://user:password@127.0.0.1/page"}
    ];
    CHECK([VeinProfile setObject:bookmarks forKey:@"bookmarks.items.v1" error:NULL]);
}

static NSButton *OpenSettings(VeinBrowser *browser) {
    [[browser featureOfClass:VeinSettings.class] showSettings:nil];
    NSButton *button = Find(browser.window.attachedSheet.contentView, NSButton.class, @"Show local address matches");
    CHECK(button);
    return button;
}

static void CheckEditing(VeinBrowser *browser) {
    NSTextView *editor = Edit(browser, @"page");
    NSArray<NSButton *> *rows = Rows(browser);
    CHECK(rows.count == 5);
    CHECK([rows.firstObject.accessibilityLabel containsString:@"Bookmark"]);
    CHECK([rows.firstObject.accessibilityLabel containsString:@"Saved café"]);
    CHECK([rows.firstObject.accessibilityLabel containsString:@"http://127.0.0.1/page/998"]);
    CHECK([rows[1].accessibilityLabel containsString:@"extra"]);
    CHECK([rows[2].accessibilityLabel containsString:@"History"]);
    CHECK([rows[2].accessibilityLabel containsString:@"/997"]);
    CHECK([rows.lastObject.accessibilityLabel containsString:@"/995"]);
    [browser.window.contentView layoutSubtreeIfNeeded];
    CHECK(rows.lastObject.visibleRect.size.height > 10);
    [editor doCommandBySelector:@selector(moveDown:)];
    [editor doCommandBySelector:@selector(moveDown:)];
    CHECK(rows[1].state && !rows[0].state && [editor.string isEqual:@"page"]);
    [editor doCommandBySelector:@selector(moveUp:)];
    CHECK(rows[0].state && !rows[1].state);
    [editor doCommandBySelector:@selector(cancelOperation:)];
    CHECK(!Rows(browser).count && browser.addressField.currentEditor == editor && [editor.string isEqual:@"page"]);

    [editor selectAll:nil];
    NSPasteboard *pasteboard = [NSPasteboard pasteboardWithUniqueName];
    CHECK([pasteboard writeObjects:@[@"OLDEST"]]);
    CHECK([editor readSelectionFromPasteboard:pasteboard]);
    [pasteboard releaseGlobally];
    CHECK(Rows(browser).count == 1 && [Rows(browser).firstObject.accessibilityLabel containsString:@"/0"]);
    [editor doCommandBySelector:@selector(moveDown:)];
    [editor setMarkedText:@"cafe" selectedRange:NSMakeRange(4, 0) replacementRange:NSMakeRange(0, editor.string.length)];
    CHECK(editor.hasMarkedText);
    CHECK(!Rows(browser).count);
    id<NSTextFieldDelegate> delegate = browser.addressField.delegate;
    CHECK(![delegate control:browser.addressField textView:editor doCommandBySelector:@selector(insertNewline:)]);
    [editor insertText:@"cafe" replacementRange:editor.markedRange];
    CHECK(!editor.hasMarkedText);
    CHECK(Rows(browser).count == 1);
    CHECK(!requests.count);

    CHECK([VeinSearch setProviderIdentifier:@"off" error:NULL]);
    [editor doCommandBySelector:@selector(insertNewline:)];
    CHECK(!requests.count && !Rows(browser).count && [editor.string isEqual:@"cafe"]);
    editor = Edit(browser, @"page");
    [editor doCommandBySelector:@selector(moveDown:)];
    [editor doCommandBySelector:@selector(moveDown:)];
    CHECK(!requests.count);
    [editor doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == 1 && [requests.lastObject isEqual:@"http://127.0.0.1/page/extra"]);
    CHECK(!browser.addressField.currentEditor && !Rows(browser).count);

    Edit(browser, @"Latest");
    [Rows(browser).firstObject performClick:nil];
    CHECK(requests.count == 2 && [requests.lastObject isEqual:@"http://127.0.0.1/page/998"]);
    CHECK([VeinSearch setProviderIdentifier:@"duckduckgo" error:NULL]);
    [Edit(browser, @"page") doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == 3 && [requests.lastObject isEqual:@"https://duckduckgo.com/?q=page"]);
    [Edit(browser, @"http://127.0.0.1/page") doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == 4 && [requests.lastObject isEqual:@"http://127.0.0.1/page"]);
}

static void CheckReranking(VeinBrowser *browser) {
    NSTextView *editor = Edit(browser, @"page");
    for (int i = 0; i < 5; i++) [editor doCommandBySelector:@selector(moveDown:)];
    CHECK(Rows(browser).lastObject.state && [Rows(browser).lastObject.accessibilityLabel containsString:@"/995"]);
    NSArray *before = VeinReadBookmarks();
    NSString *longTitle = [@"New page\u2069\u202E\nrtl" stringByPaddingToLength:1024 withString:@"x" startingAtIndex:0];
    NSArray *added = [before arrayByAddingObject:@{@"id": @"new", @"parent": @"", @"title": longTitle,
                                                   @"url": @"http://127.0.0.1/page/new"}];
    CHECK(VeinWriteBookmarks(before, added, NULL));
    CHECK(Rows(browser).count == 5 && Rows(browser).lastObject.state);
    CHECK([Rows(browser).lastObject.accessibilityLabel containsString:@"/995"]);
    NSString *label = Rows(browser)[2].accessibilityLabel;
    CHECK([label containsString:@"\u2068New page   rtl"] && [label containsString:@"\u2069   —   http://127.0.0.1/page/new"]);
    CHECK(label.length < 256);
    [editor doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == 5 && [requests.lastObject isEqual:@"http://127.0.0.1/page/995"]);
    CHECK(VeinWriteBookmarks(added, before, NULL));
}

static void CheckFolders(VeinBrowser *browser) {
    NSTextView *editor = Edit(browser, @"extra");
    CHECK(Rows(browser).count == 1);
    [editor doCommandBySelector:@selector(moveDown:)];
    NSArray *before = VeinReadBookmarks();
    NSMutableArray *moved = [before mutableCopy];
    [moved addObject:@{@"id": @"folder", @"parent": @"", @"title": @"Extra folder"}];
    NSMutableDictionary *page = [moved[1] mutableCopy];
    page[@"parent"] = @"folder";
    page[@"title"] = @"Moved page";
    moved[1] = page;
    CHECK(VeinWriteBookmarks(before, moved, NULL));
    CHECK(Rows(browser).count == 1 && [Rows(browser).firstObject.accessibilityLabel containsString:@"Moved page"]);
    CHECK(Rows(browser).firstObject.state && [editor.string isEqual:@"extra"]);
    CHECK(VeinWriteBookmarks(moved, before, NULL));
    CHECK(Rows(browser).count == 1 && [Rows(browser).firstObject.accessibilityLabel containsString:@"Saved page"]);
}

static void CheckChanges(VeinBrowser *browser, VeinBrowser *other) {
    [other.window makeKeyAndOrderFront:nil];
    [[other featureOfClass:VeinBookmarks.class] showBookmarks:nil];
    NSView *sheet = other.window.attachedSheet.contentView;
    NSTableView *table = Find(sheet, NSTableView.class, @"Bookmarks");
    CHECK(table.numberOfRows == 3);
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [browser.window makeKeyAndOrderFront:nil];
    NSTextView *editor = Edit(browser, @"page/998");
    CHECK(Rows(browser).count == 1 && [Rows(browser).firstObject.accessibilityLabel containsString:@"Bookmark"]);
    [editor doCommandBySelector:@selector(moveDown:)];
    NSButton *stale = Rows(browser).firstObject;
    [Find(sheet, NSButton.class, @"Remove") performClick:nil];
    CHECK(Rows(browser).count == 1 && [Rows(browser).firstObject.accessibilityLabel containsString:@"Latest"]);
    CHECK(Rows(browser).firstObject.state == NSControlStateValueOn);
    [stale performClick:nil];
    CHECK(requests.count == 5);
    [Find(sheet, NSButton.class, @"Done") performClick:nil];

    [other.window makeKeyAndOrderFront:nil];
    [[other featureOfClass:VeinHistory.class] showHistory:nil];
    sheet = other.window.attachedSheet.contentView;
    table = Find(sheet, NSTableView.class, @"History");
    CHECK(table.numberOfRows == 1000);
    [browser.window makeKeyAndOrderFront:nil];
    for (int i = 0; i < 2; i++) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [Find(sheet, NSButton.class, @"Delete Visit") performClick:nil];
        if (!i) CHECK([Rows(browser).firstObject.accessibilityLabel containsString:@"Article"]);
    }
    CHECK(!Rows(browser).count && [editor.string isEqual:@"page/998"]);
    [Find(sheet, NSButton.class, @"Done") performClick:nil];
    Edit(browser, @"page");
    CHECK(Rows(browser).count == 5);
    CHECK([VeinHistory clearHistoryWithError:NULL]);
    CHECK(Rows(browser).count == 1 && [Rows(browser).firstObject.accessibilityLabel containsString:@"extra"]);

    NSButton *toggle = OpenSettings(other);
    CHECK(toggle.state);
    [toggle performClick:nil];
    CHECK(!Rows(browser).count);
    Edit(browser, @"page");
    CHECK(!Rows(browser).count && requests.count == 5);
    [other.window endSheet:toggle.window];
}

void VeinTest(VeinBrowser *browser) {
    if ([NSProcessInfo.processInfo.environment[@"VEIN_MATCH_STAGE"] isEqual:@"seed"]) {
        Seed();
        VeinTestPass(browser);
        return;
    }
    requests = [NSMutableArray array];
    method_setImplementation(class_getInstanceMethod(WKWebView.class, @selector(loadRequest:)), (IMP)Capture);
    Edit(browser, @"page");
    CHECK(!Rows(browser).count);
    VeinBrowser *other = [VeinBrowser openWindowWithPrivateDataStore:nil];
    NSButton *toggle = OpenSettings(other);
    CHECK(toggle.enabled && !toggle.state);
    [toggle performClick:nil];
    CHECK(toggle.state);
    [other.window endSheet:toggle.window];

    VeinBrowser *private = [VeinPrivate openWindow];
    Edit(private, @"page");
    CHECK(!Rows(private).count);
    toggle = OpenSettings(private);
    CHECK(!toggle.enabled);
    [private.window endSheet:toggle.window];
    [private.window close];

    [browser.window makeKeyAndOrderFront:nil];
    CheckEditing(browser);
    CheckReranking(browser);
    CheckFolders(browser);
    CheckChanges(browser, other);
    [other.window close];
    VeinTestPass(browser);
}
