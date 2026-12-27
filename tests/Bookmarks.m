#import "TestApp.h"
#import "Bookmarks.h"
#import "Navigation.h"
#import "Profile.h"
#import "Tabs.h"

#define Check(condition) do { if (!(condition)) { \
    fprintf(stderr, "Bookmark check failed at line %d\n", __LINE__); exit(1); \
} } while (0)

static NSString *const Key = @"bookmarks.items.v1";
static NSString *const Title = @"Café 東京 🌸 한글 <b>plain text</b>";

static id Find(NSView *view, Class type, NSString *label) {
    if (type == NSButton.class && [view isKindOfClass:type] && [[(NSButton *)view title] isEqual:label]) return view;
    if ([view isKindOfClass:type] && (!label || [view.accessibilityLabel isEqual:label])) return view;
    for (NSView *child in view.subviews) {
        id match = Find(child, type, label);
        if (match) return match;
    }
    return nil;
}

static NSView *Sheet(VeinBrowser *browser) {
    return browser.window.attachedSheet.contentView;
}

#define WaitUntil(condition) Wait(__LINE__, ^BOOL{ return (condition); })
static void Wait(int line, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!ready()) {
        if (deadline.timeIntervalSinceNow <= 0) {
            fprintf(stderr, "Bookmark timeout at line %d\n", line);
            exit(1);
        }
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    }
}

#define Click(browser, label) ClickButton(browser, label, __LINE__)
static void ClickButton(VeinBrowser *browser, NSString *label, int line) {
    Wait(line, ^BOOL{ return [(NSButton *)Find(Sheet(browser), NSButton.class, label) isEnabled]; });
    [Find(Sheet(browser), NSButton.class, label) performClick:nil];
}

static NSArray *Bookmarks(void) {
    NSError *error = nil;
    NSArray *rows = [NSClassFromString(@"VeinProfile") objectForKey:Key error:&error];
    Check(!error);
    return rows;
}

static void Search(VeinBrowser *browser, NSString *query, NSInteger count) {
    NSSearchField *field = Find(Sheet(browser), NSSearchField.class, @"Search bookmarks");
    Check(field);
    field.stringValue = query;
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:field];
    NSTableView *table = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    Check(table && table.numberOfRows == count);
}

static BOOL PageHasFocus(VeinBrowser *browser) {
    NSResponder *first = browser.window.firstResponder;
    return [first isKindOfClass:NSView.class] && [(NSView *)first isDescendantOf:browser.webView];
}

static void CheckCurrentPage(VeinBrowser *browser, VeinBookmarks *feature, NSString *expected, BOOL save) {
    Check(Find(browser.trailingControls, NSButton.class, save ? @"Bookmark This Page…" : @"Edit Bookmark…"));
    [feature bookmarkPage:nil];
    NSTextField *title = Find(Sheet(browser), NSTextField.class, @"Title");
    NSTextField *url = Find(Sheet(browser), NSTextField.class, @"URL");
    // Provisional history loads may change WebKit's current title. The
    // saved title must still be the one from the committed fixture page.
    Check([url.stringValue isEqual:expected] && [title.stringValue isEqual:@"/p11-0"]);
    Click(browser, save ? @"Save" : @"Cancel");
    WaitUntil(!Sheet(browser));
}

static void CheckInterruptedBack(VeinBrowser *browser, VeinBookmarks *feature, NSDictionary *env) {
    WKWebView *view = browser.webView;
    NSString *base = env[@"VEIN_NAV_URL"];
    NSString *other = env[@"VEIN_NAV_OTHER"];
    Check([base hasPrefix:@"http://127.0.0.1:"] && [other hasPrefix:@"http://127.0.0.1:"]);
    WKBackForwardListItem *(^visit)(NSString *, NSString *) = ^(NSString *origin, NSString *path) {
        NSURL *url = [NSURL URLWithString:[origin stringByAppendingString:path]];
        [view loadRequest:[NSURLRequest requestWithURL:url]];
        WaitUntil(!view.loading && [view.URL isEqual:url] && [view.backForwardList.currentItem.URL isEqual:url]);
        return view.backForwardList.currentItem;
    };
    BOOL (^signal)(NSString *) = ^BOOL(NSString *name) {
        NSString *path = [env[@"VEIN_NAV_SIGNALS"] stringByAppendingPathComponent:name];
        return [NSFileManager.defaultManager fileExistsAtPath:path];
    };
    WKBackForwardListItem *slow = visit(other, @"/once");
    WKBackForwardListItem *drop = visit(other, @"/oncedrop");
    // Evict both destinations so Back has to contact the fixture again.
    for (int i = 0; i < 12; i++) visit(base, [NSString stringWithFormat:@"/p%d", i]);
    NSString *expected = [base stringByAppendingString:@"/p11"];
    WaitUntil([browser.addressField.stringValue isEqual:expected] && [view.title isEqual:@"/p11-0"]);
    CheckCurrentPage(browser, feature, expected, YES);
    Check([view goToBackForwardListItem:slow]);
    WaitUntil(signal(@"once") && view.loading);
    CheckCurrentPage(browser, feature, expected, NO);
    [view stopLoading];
    WaitUntil(signal(@"once.closed") && !view.loading);
    CheckCurrentPage(browser, feature, expected, NO);
    Check([view goToBackForwardListItem:drop]);
    WaitUntil(signal(@"dropped") && !view.loading);
    CheckCurrentPage(browser, feature, expected, NO);

    // A bookmark sheet handles its own clicks. Retrying after Cancel must
    // ask before discarding the form, even without a browser-window event.
    NSURL *form = visit(base, @"/p12").URL;
    [browser.window makeFirstResponder:view];
    [view evaluateJavaScript:@"const field = document.body.appendChild(document.createElement('input'));"
                              "field.oninput = () => document.title = field.value; field.focus();"
                              "if (document.activeElement === field) document.title = 'Focused';"
           completionHandler:nil];
    WaitUntil([view.title isEqual:@"Focused"]);
    [browser.window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:browser.window.windowNumber context:nil
        characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7]];
    WaitUntil([view.title isEqual:@"x"]);
    for (NSString *choice in @[@"Cancel", @"Leave"]) {
        Check([view.URL isEqual:form] && [view.title isEqual:@"x"]);
        [feature showBookmarks:nil];
        Click(browser, @"Open");
        WaitUntil(Find(Sheet(browser), NSButton.class, @"Leave") != nil);
        Click(browser, choice);
        WaitUntil(!Sheet(browser) && !view.loading);
    }
    WaitUntil([view.URL.absoluteString isEqual:expected] && !view.loading);
}

static void CheckEditing(VeinBrowser *browser, VeinBookmarks *feature, NSString *page) {
    Class profile = NSClassFromString(@"VeinProfile");
    NSError *error = nil;
    NSArray *rows = @[@{@"title": @"unsupported", @"url": @"javascript:alert(1)"},
                      @{@"title": @"first", @"url": page},
                      @{@"title": @"second", @"url": [page stringByAppendingString:@"#second"]}];
    Check([profile setObject:rows forKey:Key error:&error]);
    [feature showBookmarks:nil];
    Check(!browser.window.attachedSheet.preventsApplicationTerminationWhenModal);
    NSButton *open = Find(Sheet(browser), NSButton.class, @"Open");
    NSButton *newTab = Find(Sheet(browser), NSButton.class, @"Open in New Tab");
    Check(open && !open.enabled && newTab && !newTab.enabled);

    NSTableView *table = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:2] byExtendingSelection:NO];
    Check(open.enabled && table.clickedRow == -1);
    [table sendAction:table.doubleAction to:table.target];
    Check(Sheet(browser) && table.selectedRow == 2);
    Click(browser, @"Edit…");
    Check(browser.window.attachedSheet.preventsApplicationTerminationWhenModal);
    NSTextField *url = Find(Sheet(browser), NSTextField.class, @"URL");
    NSTextField *title = Find(Sheet(browser), NSTextField.class, @"Title");
    Check(title.currentEditor && !url.currentEditor);
    [(NSTextView *)title.currentEditor insertTab:nil];
    Check(!title.currentEditor && url.currentEditor);
    url.stringValue = page;
    Click(browser, @"Save");
    Check([Bookmarks() isEqual:rows] && url.window);
    url.stringValue = [page stringByAppendingString:@"%E6%9D%B1/京?f[0]=a%20b"];
    Check([url.stringValue hasSuffix:@"京?f[0]=a%20b"]);
    Click(browser, @"Save");
    table = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    Check(table && table.selectedRow == 2);
    NSString *stored = Bookmarks()[2][@"url"];
    Check([stored hasPrefix:[page stringByAppendingString:@"%E6%9D%B1/%E4%BA%AC?"]]);
    Check([stored isEqual:[page stringByAppendingString:@"%E6%9D%B1/%E4%BA%AC?f%5B0%5D=a%20b"]]);
    Check(!browser.window.attachedSheet.preventsApplicationTerminationWhenModal);

    Click(browser, @"Edit…");
    url = Find(Sheet(browser), NSTextField.class, @"URL");
    url.stringValue = [page stringByAppendingString:@"?q=a\\b#c\\d"];
    Click(browser, @"Save");
    Check([Bookmarks()[2][@"url"] isEqual:[page stringByAppendingString:@"?q=a%5Cb#c%5Cd"]]);

    // Preserve IPv6 brackets and opaque path bytes even when the path
    // cannot be decoded as UTF-8. Escape only the literal percent and hash.
    Click(browser, @"Edit…");
    url = Find(Sheet(browser), NSTextField.class, @"URL");
    url.stringValue = @"https://[::1]:443/%FF/a%2Fb?x=10% + 50%25#京#%20";
    Click(browser, @"Save");
    Check([Bookmarks()[2][@"url"] isEqual:@"https://[::1]/%FF/a%2Fb?x=10%25%20+%2050%25#%E4%BA%AC%23%20"]);
    table = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    Check(table && table.selectedRow == 2);
    Click(browser, @"Remove");
    Check(table.selectedRow == -1 && Bookmarks().count == 2);
    NSButton *remove = Find(Sheet(browser), NSButton.class, @"Remove");
    Check(remove && !remove.enabled);

    // A second window can change a record while its editor is open.
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    Click(browser, @"Edit…");
    NSArray *changed = @[rows[0], @{@"title": @"other window", @"url": page}];
    Check([profile setObject:changed forKey:Key error:&error]);
    Click(browser, @"Save");
    Check([Bookmarks() isEqual:changed]);
    Click(browser, @"Cancel");
    Click(browser, @"Done");
}

void VeinTest(VeinBrowser *browser) {
    VeinBookmarks *feature = [browser featureOfClass:NSClassFromString(@"VeinBookmarks")];
    Check(feature);
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *phase = env[@"VEIN_BOOKMARK_PHASE"];
    WKWebView *initial = browser.webView;
    WaitUntil(!initial.loading && initial.backForwardList.currentItem != nil);
    if ([phase isEqual:@"history"]) {
        CheckInterruptedBack(browser, feature, env);
        VeinTestPass(browser);
        return;
    }
    NSString *page = [env[@"VEIN_NAV_URL"] stringByAppendingString:@"/p0/"];
    Check([page hasPrefix:@"http://127.0.0.1:"]);
    NSString *edited = [page stringByAppendingString:@"%E6%9D%B1/%E4%BA%AC%2F?f%5B0%5D=a%20b%26c#edited"];
    if ([phase isEqual:@"save"]) {
        [feature bookmarkPage:nil];
        Check(!Sheet(browser));
        [initial loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:page]]];
        WaitUntil([initial.title isEqual:@"/p0/-0"] && !initial.loading &&
                  [browser.addressField.stringValue isEqual:page]);
        NSMenu *menu = [NSApp.mainMenu itemWithTitle:@"Bookmarks"].submenu;
        NSMenuItem *add = [menu itemWithTitle:@"Bookmark This Page…"];
        NSMenuItem *list = [menu itemWithTitle:@"Show Bookmarks"];
        Check(add && list && [feature validateMenuItem:add] && [feature validateMenuItem:list]);
        [browser.window miniaturize:nil];
        WaitUntil(browser.window.miniaturized);
        Check(![feature validateMenuItem:add] && ![feature validateMenuItem:list]);
        [browser.window deminiaturize:nil];
        WaitUntil(!browser.window.miniaturized && browser.window.visible);
        [feature bookmarkPage:nil];
        NSTextField *title = Find(Sheet(browser), NSTextField.class, @"Title");
        NSTextField *url = Find(Sheet(browser), NSTextField.class, @"URL");
        Check([title.stringValue isEqual:initial.title] && [url.stringValue isEqual:page]);
        WaitUntil(title.window && url.window && title.frame.size.width > 200 && url.frame.size.width > 200);
        title.stringValue = Title;
        for (NSString *bad in @[@"javascript:alert(1)", @"file:///tmp/", @"https://", @"http://x@127.0.0.1/",
                                 @"https://127.0.0.1\\other/?q=a", @"http://127.0.0.1/a\\b",
                                 @"https://127.0.0.1:99999999999999999999/"]) {
            url.stringValue = bad;
            Click(browser, @"Save");
            Check(Sheet(browser) && !Bookmarks().count);
        }
        url.stringValue = page;
        // A damaged record must survive an attempted save. The editor stays open.
        Class profile = NSClassFromString(@"VeinProfile");
        NSError *error = nil;
        Check([profile setObject:@[@"malformed"] forKey:Key error:&error]);
        Click(browser, @"Save");
        Check([Bookmarks() isEqual:@[@"malformed"]] && [title.stringValue isEqual:Title] && Sheet(browser));
        Check([profile setObject:nil forKey:Key error:&error]);
        Click(browser, @"Save");
        WaitUntil(!Sheet(browser));
        Check(Find(browser.trailingControls, NSButton.class, @"Edit Bookmark…"));
        [feature bookmarkPage:nil];
        title = Find(Sheet(browser), NSTextField.class, @"Title");
        Check([title.stringValue isEqual:Title]);
        title.stringValue = @"Updated title";
        Click(browser, @"Save");
        WaitUntil(!Sheet(browser));
        Check(Bookmarks().count == 1 && [Bookmarks()[0][@"title"] isEqual:@"Updated title"]);
        [feature showBookmarks:nil];
        Click(browser, @"Edit…");
        title = Find(Sheet(browser), NSTextField.class, @"Title");
        url = Find(Sheet(browser), NSTextField.class, @"URL");
        title.stringValue = Title;
        url.stringValue = [page stringByAppendingString:@"%E6%9D%B1/京%2F?f[0]=a%20b%26c#edited"];
        Click(browser, @"Save");
        NSString *stored = Bookmarks()[0][@"url"];
        Check([stored hasPrefix:[page stringByAppendingString:@"%E6%9D%B1/%E4%BA%AC%2F?"]]);
        Check([stored hasSuffix:@"?f%5B0%5D=a%20b%26c#edited"]);
        Check([stored isEqual:edited]);
        Search(browser, @"edited", 1);
        Check(Find(browser.trailingControls, NSButton.class, @"Bookmark This Page…"));
        Click(browser, @"Done");
    } else if ([phase isEqual:@"reopen"]) {
        VeinNavigation *navigation = [browser featureOfClass:NSClassFromString(@"VeinNavigation")];
        [browser focusAddress];
        NSTextField *address = browser.addressField;
        [address.currentEditor insertText:@"unfinished address"];
        Check(navigation.editing);
        NSRange selection = NSMakeRange(2, 5);
        address.currentEditor.selectedRange = selection;
        [feature showBookmarks:nil];
        Click(browser, @"Done");
        WaitUntil(!Sheet(browser) && navigation.editing &&
                  [address.currentEditor.string isEqual:@"unfinished address"] &&
                  NSEqualRanges(address.currentEditor.selectedRange, selection));
        [feature showBookmarks:nil];
        Search(browser, @"missing", 0);
        Search(browser, @"한글".decomposedStringWithCanonicalMapping, 1);
        Search(browser, @"CAFE 東京", 1);
        NSTableView *table = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
        NSTextField *cell = [table viewAtColumn:0 row:0 makeIfNecessary:YES];
        Check([cell.stringValue isEqual:Title]);
        Search(browser, @"#EDITED", 1);
        Click(browser, @"Open");
        WaitUntil([initial.URL.absoluteString isEqual:edited] && !initial.loading && !Sheet(browser));
        // The loopback fixture echoes the raw request target in the title.
        // Escaped separators must stay escaped, and fragments stay local.
        WaitUntil([initial.title isEqual:@"/p0/%E6%9D%B1/%E4%BA%AC%2F?f%5B0%5D=a%20b%26c-0"]);
        WaitUntil(PageHasFocus(browser) && [browser.addressField.stringValue isEqual:edited]);
        Check(browser.webView == initial);
        VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
        NSUInteger before = tabs.webViews.count;
        [browser focusAddress];
        [address.currentEditor insertText:@"unfinished address"];
        Check(navigation.editing);
        [feature showBookmarks:nil];
        Click(browser, @"Open in New Tab");
        WaitUntil(browser.webView != initial && [browser.webView.URL.absoluteString isEqual:edited] &&
                   !browser.webView.loading && !Sheet(browser));
        Check(tabs.webViews.count == before + 1);
        WaitUntil(PageHasFocus(browser) && [browser.addressField.stringValue isEqual:edited]);
        WKWebView *second = browser.webView;
        [second loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:page]]];
        WaitUntil([second.URL.absoluteString isEqual:page] && !second.loading &&
                  Find(browser.trailingControls, NSButton.class, @"Bookmark This Page…"));
        [tabs selectWebView:initial];
        Check(Find(browser.trailingControls, NSButton.class, @"Edit Bookmark…"));
        [feature showBookmarks:nil];
        Click(browser, @"Remove");
        Search(browser, @"", 0);
        Check(!Bookmarks().count);
        Click(browser, @"Done");
    } else {
        Check([phase isEqual:@"deleted"] && !Bookmarks().count);
        CheckEditing(browser, feature, page);
    }
    WaitUntil(!Sheet(browser));
    VeinTestPass(browser);
}
