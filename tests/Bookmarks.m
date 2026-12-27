#import "TestApp.h"
#import "BookmarkCollection.h"
#import "Bookmarks.h"
#import "Navigation.h"
#import "Profile.h"
#import "Tabs.h"
#import <sys/stat.h>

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

static NSPopUpButton *DestinationPicker(VeinBrowser *browser) {
    NSPopUpButton *picker = Find(Sheet(browser), NSPopUpButton.class, @"Destination folder");
    Check(picker && picker.selectedItem);
    return picker;
}

static void SetTitle(VeinBrowser *browser, NSString *name) {
    NSTextField *field = Find(Sheet(browser), NSTextField.class, @"Title");
    Check(field);
    field.stringValue = name;
}

static BOOL Shows(NSView *view, NSString *text) {
    if ([view isKindOfClass:NSTextField.class] && [((NSTextField *)view).stringValue containsString:text]) return YES;
    for (NSView *child in view.subviews) if (Shows(child, text)) return YES;
    return NO;
}

static void Shortcut(VeinBrowser *browser, NSString *text, unsigned short code, NSEventModifierFlags flags) {
    NSWindow *panel = browser.window.attachedSheet;
    NSEvent *key = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:panel.windowNumber context:nil
        characters:text charactersIgnoringModifiers:text isARepeat:NO keyCode:code];
    Check([panel performKeyEquivalent:key]);
}

static void CheckConcurrentEdits(VeinBrowser *browser) {
    VeinBrowser *other = [VeinBrowser openRegularWindow];
    VeinBookmarks *manager = [other featureOfClass:NSClassFromString(@"VeinBookmarks")];
    [manager showBookmarks:nil];
    Search(browser, @"Travel", 1);
    Search(other, @"Travel", 1);
    Click(browser, @"Remove");
    Check(Shows(Sheet(browser), @"4 items"));
    Click(other, @"Open");
    Click(other, @"New Folder…");
    SetTitle(other, @"Added elsewhere");
    Click(other, @"Save");
    NSArray *updated = Bookmarks();
    Click(browser, @"Remove Folder");
    Check([Bookmarks() isEqual:updated] && Shows(Sheet(browser), @"Bookmarks changed"));
    Click(browser, @"Cancel");

    Search(browser, @"Added elsewhere", 1);
    Click(browser, @"Edit…");
    SetTitle(browser, @"Stale");
    Click(other, @"Edit…");
    SetTitle(other, @"New title");
    Click(other, @"Save");
    updated = Bookmarks();
    Click(browser, @"Save");
    Check([Bookmarks() isEqual:updated] && Shows(Sheet(browser), @"Bookmarks changed"));
    Click(browser, @"Cancel");

    // The selected destination can change even if the page is unchanged.
    Search(browser, @"Another page", 1);
    Click(browser, @"Edit…");
    NSPopUpButton *picker = DestinationPicker(browser);
    [picker selectItemWithTitle:@"Travel › New title"];
    Check([picker.selectedItem.representedObject isEqual:updated.lastObject[@"id"]]);
    Click(other, @"Edit…");
    SetTitle(other, @"Renamed destination");
    Click(other, @"Save");
    updated = Bookmarks();
    Check([updated.lastObject[@"title"] isEqual:@"Renamed destination"]);
    Click(browser, @"Save");
    Check([Bookmarks() isEqual:updated] && Shows(Sheet(browser), @"Bookmarks changed"));
    Click(browser, @"Cancel");

    // Changes to different records should both survive.
    Search(browser, @"Another page", 1);
    Click(browser, @"Edit…");
    SetTitle(browser, @"First window");
    Search(other, @"Moved page", 1);
    Click(other, @"Edit…");
    SetTitle(other, @"Second window");
    Click(other, @"Save");
    Click(browser, @"Save");
    Check([Bookmarks()[4][@"title"] isEqual:@"First window"]);
    Check([Bookmarks()[1][@"title"] isEqual:@"Second window"]);

    // Cancelling creation must not reselect a row edited in another window.
    Search(browser, @"destination", 1);
    Search(other, @"destination", 1);
    Click(browser, @"New Folder…");
    Click(other, @"Edit…");
    SetTitle(other, @"Final destination");
    Click(other, @"Save");
    Click(browser, @"Cancel");
    NSTableView *table = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    Check(table.numberOfRows == 1 && table.selectedRow == -1);
    Click(browser, @"New Folder…");
    Click(browser, @"Cancel");
    table = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    Check(table.selectedRow == -1);
    Check(![(NSButton *)Find(Sheet(browser), NSButton.class, @"Remove") isEnabled]);

    // Even a replacement with identical fields must not inherit selection.
    Search(browser, @"Final destination", 1);
    Check(table.selectedRow == 0);
    Click(other, @"Remove");
    Click(other, @"Remove Folder");
    Click(other, @"New Folder…");
    [DestinationPicker(other) selectItemWithTitle:@"Travel"];
    SetTitle(other, @"Final destination");
    Click(other, @"Save");
    Check(table.numberOfRows == 1 && table.selectedRow == -1);
    Check(![(NSButton *)Find(Sheet(browser), NSButton.class, @"Remove") isEnabled]);
    Click(other, @"Done");
    WaitUntil(!Sheet(other));
    [other.window performClose:nil];
}

static void CheckInvalidMoves(NSArray *rows) {
    NSMutableDictionary *ancestor = [rows[2] mutableCopy];
    NSMutableArray *move = [rows mutableCopy];
    move[2] = ancestor;
    for (NSString *parent in @[rows[3][@"id"], rows[2][@"id"], rows[0][@"id"], @"missing"]) {
        ancestor[@"parent"] = parent;
        Check(!VeinWriteBookmarks(rows, move, NULL));
        Check([Bookmarks() isEqual:rows]);
    }
    NSMutableArray *deep = [rows mutableCopy];
    NSString *parent = rows[3][@"id"];
    for (NSUInteger level = 3; level <= VeinBookmarkMaxDepth + 1; level++) {
        NSString *key = NSUUID.UUID.UUIDString;
        [deep addObject:@{@"id": key, @"parent": parent, @"title": @"Level"}];
        parent = key;
    }
    Check(!VeinWriteBookmarks(rows, deep, NULL));
    Check([Bookmarks() isEqual:rows]);
}

static void CheckFolders(VeinBrowser *browser, VeinBookmarks *feature, NSString *page) {
    NSArray *legacy = @[@{@"title": @"Zürich", @"url": page},
                        @{@"title": @"Second", @"url": [page stringByAppendingString:@"#two"]}];
    Check([Bookmarks() isEqual:legacy]);
    [feature showBookmarks:nil];
    Search(browser, @"", 2);
    Check([Bookmarks() isEqual:legacy]);
    Check(Find(Sheet(browser), NSButton.class, @"New Folder…"));
    Search(browser, @"/p0/", 2);
    NSTableView *list = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    [list selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    Click(browser, @"New Folder…");
    Click(browser, @"Cancel");
    list = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    NSSearchField *filter = Find(Sheet(browser), NSSearchField.class, @"Search bookmarks");
    BOOL restored = list.selectedRow == 1 && [filter.stringValue isEqual:@"/p0/"];
    if (!restored) fprintf(stderr, "Cancel did not restore the selected search result\n");
    Check([Bookmarks() isEqual:legacy]);
    Click(browser, @"New Folder…");
    NSTextField *title = Find(Sheet(browser), NSTextField.class, @"Title");
    title.stringValue = @"Travel";
    Click(browser, @"Save");
    list = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    filter = Find(Sheet(browser), NSSearchField.class, @"Search bookmarks");
    BOOL revealed = !filter.stringValue.length && list.numberOfRows == 3 && list.selectedRow == 2;
    if (!revealed) fprintf(stderr, "Created folder hidden or unselected\n");
    Check(restored && revealed);
    NSArray *saved = Bookmarks();
    Check(saved.count == 3 && [saved[2][@"title"] isEqual:@"Travel"] && !saved[2][@"url"]);
    for (NSUInteger i = 0; i < legacy.count; i++) {
        Check([saved[i][@"parent"] isEqual:@""] && [saved[i][@"id"] length]);
        Check([saved[i][@"title"] isEqual:legacy[i][@"title"]] && [saved[i][@"url"] isEqual:legacy[i][@"url"]]);
    }
    // A duplicate name is legal. The picker and stored identities distinguish them.
    Click(browser, @"New Folder…");
    SetTitle(browser, @"Travel");
    Click(browser, @"Save");
    NSArray *duplicates = Bookmarks();
    Check(duplicates.count == 4 && ![duplicates[2][@"id"] isEqual:duplicates[3][@"id"]]);
    Click(browser, @"New Folder…");
    NSPopUpButton *picker = DestinationPicker(browser);
    Check(picker.numberOfItems == 3 && ![[picker itemTitleAtIndex:1] isEqual:[picker itemTitleAtIndex:2]]);
    Click(browser, @"Cancel");
    Search(browser, @"Travel", 2);
    NSTableView *table = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    Click(browser, @"Edit…");
    SetTitle(browser, @"京都");
    picker = DestinationPicker(browser);
    Check(picker.numberOfItems == 2);
    [picker selectItemAtIndex:1];
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *home = env[@"HOME"];
    Check([[home stringByResolvingSymlinksInPath] isEqual:[env[@"VEIN_TEST_HOME"] stringByResolvingSymlinksInPath]]);
    Check([home isEqual:env[@"CFFIXED_USER_HOME"]]);
    NSString *directory = [home stringByAppendingPathComponent:@"Library/Application Support/Vein"];
    Check(chmod(directory.fileSystemRepresentation, 0500) == 0);
    Click(browser, @"Save");
    Check(chmod(directory.fileSystemRepresentation, 0700) == 0);
    Check([Bookmarks() isEqual:duplicates] && Shows(Sheet(browser), @"Couldn’t save bookmarks"));
    Click(browser, @"Save");
    Check([Bookmarks()[3][@"parent"] isEqual:duplicates[2][@"id"]]);
    CheckInvalidMoves(Bookmarks());
    Search(browser, @"Travel", 1);
    Click(browser, @"Edit…");
    Check(DestinationPicker(browser).numberOfItems == 1); // Neither itself nor its child.
    Click(browser, @"Cancel");

    // Move the selected search result entirely with keyboard equivalents.
    Search(browser, @"#two", 1);
    Shortcut(browser, @"i", 34, NSEventModifierFlagCommand);
    for (int i = 0; i < 2; i++) {
        Shortcut(browser, @"\uf701", 125, NSEventModifierFlagCommand | NSEventModifierFlagOption);
    }
    Check([DestinationPicker(browser).selectedItem.representedObject isEqual:duplicates[3][@"id"]]);
    Shortcut(browser, @"\r", 36, 0);
    Check([Bookmarks()[1][@"parent"] isEqual:duplicates[3][@"id"]]);
    Click(browser, @"Edit…");
    SetTitle(browser, @"Moved page");
    Click(browser, @"Save");
    Click(browser, @"Done");
    WaitUntil(!Sheet(browser));
    NSString *third = [page stringByAppendingString:@"extra"];
    [browser.webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:third]]];
    WaitUntil(!browser.webView.loading && [browser.addressField.stringValue isEqual:third]);
    [feature bookmarkPage:nil];
    picker = DestinationPicker(browser);
    [picker selectItemAtIndex:2];
    SetTitle(browser, @"Another page");
    Click(browser, @"Save");
    WaitUntil(!Sheet(browser));
    Check([Bookmarks()[4][@"parent"] isEqual:duplicates[3][@"id"]]);
    Check(Find(browser.trailingControls, NSButton.class, @"Edit Bookmark…"));
}

static void CheckFolderRelaunch(VeinBrowser *browser, VeinBookmarks *feature, NSString *page) {
    NSArray *rows = Bookmarks();
    Check(rows.count == 5 && [rows[0][@"title"] isEqual:@"Zürich"] && [rows[0][@"url"] isEqual:page]);
    Check([rows[1][@"title"] isEqual:@"Moved page"] && [rows[1][@"parent"] isEqual:rows[3][@"id"]]);
    Check([rows[3][@"title"] isEqual:@"京都"] && [rows[3][@"parent"] isEqual:rows[2][@"id"]]);
    Check([rows[4][@"parent"] isEqual:rows[3][@"id"]]);
    [feature showBookmarks:nil];
    Search(browser, @"", 2);
    Search(browser, @"京都", 1);
    Click(browser, @"Open");
    NSPopUpButton *location = Find(Sheet(browser), NSPopUpButton.class, @"Current folder");
    Check([location.selectedItem.representedObject isEqual:rows[3][@"id"]]);
    Search(browser, @"", 2);
    for (int i = 0; i < 2; i++) {
        Shortcut(browser, @"\uf700", 126, NSEventModifierFlagCommand | NSEventModifierFlagOption);
    }
    Check([location.selectedItem.representedObject isEqual:@""]);
    Search(browser, @"Moved page", 1);
    NSTableView *table = Find(Sheet(browser), NSTableView.class, @"Bookmarks");
    NSTextField *path = [table viewAtColumn:2 row:0 makeIfNecessary:YES];
    Check([path.stringValue isEqual:@"Travel › 京都"]);
    Search(browser, @"#two", 1);
    Click(browser, @"Open");
    WaitUntil(!Sheet(browser) && !browser.webView.loading &&
              [browser.webView.URL.absoluteString isEqual:[page stringByAppendingString:@"#two"]]);
    // Navigation publishes the committed address on its next main-queue sync.
    WaitUntil(Find(browser.trailingControls, NSButton.class, @"Edit Bookmark…") != nil);
    // A transient failed read must not strand Command-D on the stale cache.
    Class profile = NSClassFromString(@"VeinProfile");
    Check([profile setObject:@[@"malformed"] forKey:Key error:NULL]);
    [NSNotificationCenter.defaultCenter postNotificationName:@"VeinBookmarksChanged" object:nil];
    [feature bookmarkPage:nil];
    Click(browser, @"Save");
    Check(Shows(Sheet(browser), @"Couldn’t read bookmarks"));
    Check([profile setObject:rows forKey:Key error:NULL]);
    Click(browser, @"Cancel");
    WaitUntil(!Sheet(browser));
    [feature bookmarkPage:nil];
    Check([DestinationPicker(browser).selectedItem.representedObject isEqual:rows[3][@"id"]]);
    Click(browser, @"Save");
    WaitUntil(!Sheet(browser));
    [feature showBookmarks:nil];
    Search(browser, @"Travel", 1);
    Click(browser, @"Remove");
    Check(Shows(Sheet(browser), @"4 items"));
    Click(browser, @"Cancel");
    Check([Bookmarks() isEqual:rows]);
    CheckConcurrentEdits(browser);
    Search(browser, @"Travel", 1);
    Click(browser, @"Remove");
    Check(Shows(Sheet(browser), @"5 items"));
    Click(browser, @"Remove Folder");
    Check([Bookmarks() isEqual:@[rows[0]]]);
    Check(Find(browser.trailingControls, NSButton.class, @"Bookmark This Page…"));
    // Keep long titles intact while bounding repeated parent text in pickers.
    NSString *prefix = [@"" stringByPaddingToLength:119 withString:@"a" startingAtIndex:0];
    NSString *name = [prefix stringByAppendingString:@"🌸 long title"];
    Click(browser, @"New Folder…");
    SetTitle(browser, name);
    Click(browser, @"Save");
    Check([Bookmarks()[1][@"title"] isEqual:name]);
    Click(browser, @"New Folder…");
    Check([[DestinationPicker(browser) itemTitleAtIndex:1] isEqual:[prefix stringByAppendingString:@"…"]]);
    Click(browser, @"Cancel");
    Click(browser, @"Done");
    WaitUntil(!Sheet(browser));

    // Verify indexed search across mutations/diacritics/boundaries/locale change,
    // O(1) star refresh across add/edit/delete, and deep child-before-parent Subtree().
    NSMutableArray *deep = [NSMutableArray array];
    NSMutableArray<NSString *> *chain = [NSMutableArray arrayWithCapacity:30];
    for (NSUInteger d = 0; d < 30; d++) [chain addObject:NSUUID.UUID.UUIDString];
    NSString *deepURL = [page stringByAppendingString:@"deep-leaf"];
    NSString *editedURL = [page stringByAppendingString:@"deep-edited"];
    NSString *keepURL = [page stringByAppendingString:@"keep-top"];
    NSString *leafID = NSUUID.UUID.UUIDString;
    // Place bookmarks BEFORE their ancestor folders (child-before-parent order).
    [deep addObject:@{@"id": leafID, @"parent": chain.lastObject,
                      @"title": @"Café 한글 alpha", @"url": deepURL}];
    [deep addObject:@{@"id": NSUUID.UUID.UUIDString, @"parent": chain[15],
                      @"title": @"Nested mid", @"url": [page stringByAppendingString:@"mid-leaf"]}];
    [deep addObject:@{@"id": NSUUID.UUID.UUIDString, @"parent": @"",
                      @"title": @"Keep Top", @"url": keepURL}];
    for (NSInteger d = 29; d >= 0; d--) {
        [deep addObject:@{@"id": chain[d], @"parent": d == 0 ? @"" : chain[d - 1],
                          @"title": d == 0 ? @"DeepRoot" : [NSString stringWithFormat:@"Depth %ld", (long)d]}];
    }
    NSArray *beforeDeep = VeinReadBookmarks();
    Check(VeinWriteBookmarks(beforeDeep, deep, NULL));

    // Navigate to deepURL and verify star reflects bookmarked state via URL index.
    [browser.webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:deepURL]]];
    WaitUntil(!browser.webView.loading && [browser.webView.URL.absoluteString isEqual:deepURL]);
    WaitUntil(Find(browser.trailingControls, NSButton.class, @"Edit Bookmark…") != nil);

    // Search via enumerateMatchesForQuery: (diacritics, decomposed Hangul, boundary non-match, early stop).
    __block NSMutableArray<NSString *> *hits = [NSMutableArray array];
    [feature enumerateMatchesForQuery:@"cafe" usingBlock:^BOOL(NSString *t, NSURL *u) {
        [hits addObject:u.absoluteString];
        return YES;
    }];
    Check(hits.count == 1 && [hits[0] isEqual:deepURL]);
    hits = [NSMutableArray array];
    [feature enumerateMatchesForQuery:@"한글".decomposedStringWithCanonicalMapping usingBlock:^BOOL(NSString *t, NSURL *u) {
        [hits addObject:u.absoluteString];
        return YES;
    }];
    Check(hits.count == 1 && [hits[0] isEqual:deepURL]);
    // Boundary non-match across title ("...alpha") and URL ("http://...").
    hits = [NSMutableArray array];
    [feature enumerateMatchesForQuery:@"alphahttp" usingBlock:^BOOL(NSString *t, NSURL *u) {
        [hits addObject:u.absoluteString];
        return YES;
    }];
    Check(hits.count == 0);
    // Early-stop stops after 1 match even though 3 bookmarks match "http://".
    hits = [NSMutableArray array];
    [feature enumerateMatchesForQuery:@"http://" usingBlock:^BOOL(NSString *t, NSURL *u) {
        [hits addObject:u.absoluteString];
        return NO;
    }];
    Check(hits.count == 1);
    // Locale-change notification invalidates and rebuilds search index cleanly.
    [NSNotificationCenter.defaultCenter postNotificationName:NSCurrentLocaleDidChangeNotification object:nil];
    hits = [NSMutableArray array];
    [feature enumerateMatchesForQuery:@"CAFE" usingBlock:^BOOL(NSString *t, NSURL *u) {
        [hits addObject:u.absoluteString];
        return YES;
    }];
    Check(hits.count == 1 && [hits[0] isEqual:deepURL]);

    // Edit the leaf bookmark URL/title -> both search index and URL index must update.
    NSMutableArray *editedDeep = [deep mutableCopy];
    editedDeep[0] = @{@"id": leafID, @"parent": chain.lastObject,
                      @"title": @"Renamed Zürich", @"url": editedURL};
    Check(VeinWriteBookmarks(deep, editedDeep, NULL));
    Check(Find(browser.trailingControls, NSButton.class, @"Bookmark This Page…") != nil);
    hits = [NSMutableArray array];
    [feature enumerateMatchesForQuery:@"cafe" usingBlock:^BOOL(NSString *t, NSURL *u) {
        [hits addObject:u.absoluteString];
        return YES;
    }];
    Check(hits.count == 0);
    hits = [NSMutableArray array];
    [feature enumerateMatchesForQuery:@"zurich" usingBlock:^BOOL(NSString *t, NSURL *u) {
        [hits addObject:u.absoluteString];
        return YES;
    }];
    Check(hits.count == 1 && [hits[0] isEqual:editedURL]);

    // Restore original URL so star turns back on, then delete the 30-level folder via Bookmarks Manager.
    Check(VeinWriteBookmarks(editedDeep, deep, NULL));
    Check(Find(browser.trailingControls, NSButton.class, @"Edit Bookmark…") != nil);
    [feature showBookmarks:nil];
    Search(browser, @"DeepRoot", 1);
    Click(browser, @"Remove");
    Check(Shows(Sheet(browser), @"32 items"));
    Click(browser, @"Remove Folder");
    NSArray *afterDelete = Bookmarks();
    Check(afterDelete.count == 1 && [afterDelete[0][@"url"] isEqual:keepURL]);
    Check(Find(browser.trailingControls, NSButton.class, @"Bookmark This Page…") != nil);
    Search(browser, @"cafe", 0);
    Search(browser, @"Keep Top", 1);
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
    } else if ([phase isEqual:@"folders"]) {
        CheckFolders(browser, feature, page);
    } else if ([phase isEqual:@"nested"]) {
        CheckFolderRelaunch(browser, feature, page);
    } else {
        Check([phase isEqual:@"deleted"] && !Bookmarks().count);
        CheckEditing(browser, feature, page);
    }
    WaitUntil(!Sheet(browser));
    VeinTestPass(browser);
}
