#import "WebSteps.h"
#import "Menus.h"
#import "Tabs.h"
#import <objc/runtime.h>
#import <unistd.h>

static NSString *const entry = @"/editor?item=pen&count=3#entry";
static NSString *const draft = @"/editor?item=pen&count=3#draft";

static NSURL *page(NSString *path) {
    return site(@"DESK_PORT", path);
}

static VeinTabs *tabs(VeinBrowser *browser) {
    return [browser featureOfClass:VeinTabs.class];
}

static void activate(VeinBrowser *browser) {
    [browser.window makeKeyAndOrderFront:nil];
    if (!browser.window.mainWindow) {
        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification
                                                           object:browser.window];
    }
}

static void command(VeinBrowser *browser, NSString *group, NSString *name) {
    activate(browser);
    NSMenu *menu = VeinMenu(browser, group);
    [menu update];
    NSMenuItem *item = [menu itemWithTitle:name];
    require(item.enabled, "menu command unavailable");
    [menu performActionForItemAtIndex:[menu indexOfItem:item]];
}

static id find(NSView *view, Class type, NSString *name) {
    if ([view isKindOfClass:type] &&
        ([view.accessibilityLabel isEqual:name] ||
         (type == NSButton.class && [[(NSButton *)view title] isEqual:name]) ||
         (type == NSTextField.class && [[(NSTextField *)view stringValue] containsString:name]))) return view;
    for (NSView *child in view.subviews) {
        id match = find(child, type, name);
        if (match) return match;
    }
    return nil;
}

static NSButton *button(VeinBrowser *browser, NSString *name) {
    return find(browser.window.attachedSheet.contentView, NSButton.class, name);
}

static void press(VeinBrowser *browser, NSString *name) {
    waitFor(^BOOL{ return button(browser, name).enabled; });
    [button(browser, name) performClick:nil];
}

static void dismiss(VeinBrowser *browser, NSString *name) {
    press(browser, name);
    waitFor(^BOOL{ return !browser.window.attachedSheet; });
}

static void fill(NSTextField *field, NSString *text) {
    [field selectText:nil];
    NSTextView *editor = (id)field.currentEditor;
    require(editor != nil, "missing field editor");
    [editor insertText:text replacementRange:NSMakeRange(0, editor.string.length)];
}

// Only the system file choices are synthetic. Vein still owns the sheets,
// import and export, navigation policy, transfer and file writes.
static NSURL *choice;

static NSURL *file(NSString *name) {
    NSString *root = NSProcessInfo.processInfo.environment[@"DAY_FILES"];
    return [NSURL fileURLWithPath:[root stringByAppendingPathComponent:name]];
}

@interface JourneyPicker : NSObject
@property NSString *message, *nameFieldStringValue;
@property BOOL extensionHidden;
@property NSArray *allowedContentTypes;
@property NSURL *URL;
@end

@implementation JourneyPicker
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))done {
    require(choice && window, "unexpected file choice");
    self.URL = choice;
    choice = nil;
    done(NSModalResponseOK);
}
@end

static void importTree(VeinBrowser *browser, BOOL empty) {
    choice = file(empty ? @"export.html" : @"import.html");
    command(browser, @"Bookmarks", @"Import Bookmarks…");
    waitFor(^BOOL{ return button(browser, @"Import") != nil; });
    NSString *counts = empty ? @"6 accepted, 0 duplicates, 0 skipped" : @"4 accepted, 0 duplicates, 0 skipped";
    require(find(browser.window.attachedSheet.contentView, NSTextField.class, counts) != nil,
            "wrong import preview");
    dismiss(browser, @"Import");
}

static void editAndExport(VeinBrowser *browser) {
    begin(@"edit the nested bookmark");
    command(browser, @"Bookmarks", @"Show Bookmarks");
    NSView *list = browser.window.attachedSheet.contentView;
    fill(find(list, NSTextField.class, @"Search bookmarks"), @"New quantity");
    NSTableView *table = find(list, NSTableView.class, @"Bookmarks");
    require(table.numberOfRows == 1 && table.selectedRow == 0, "missing imported page");
    press(browser, @"Edit…");
    NSTextField *title = find(browser.window.attachedSheet.contentView, NSTextField.class, @"New quantity");
    require([title.stringValue isEqual:@"New quantity"], "wrong bookmark selected");
    fill(title, @"Réserve 東京");
    press(browser, @"Save");
    dismiss(browser, @"Done");

    begin(@"export the edited tree");
    NSURL *export = file(@"export.html");
    choice = export;
    command(browser, @"Bookmarks", @"Export Bookmarks…");
    waitFor(^BOOL{ return [export checkResourceIsReachableAndReturnError:nil]; });
}

static NSArray<NSButton *> *matches(VeinBrowser *browser, NSString *query) {
    [browser focusAddress];
    fill(browser.addressField, query);
    NSStackView *list = find(browser.window.contentView, NSStackView.class, @"Local address matches");
    return list.hiddenOrHasHiddenAncestor ? @[] : list.arrangedSubviews;
}

static WKWebView *openEntry(VeinBrowser *browser) {
    NSArray<NSButton *> *rows = matches(browser, @"東京");
    require(rows.count == 1 && [rows.firstObject.accessibilityLabel containsString:@"Bookmark"],
            "missing edited bookmark match");
    [rows.firstObject performClick:nil];
    loaded(browser.webView, page(entry), @"Stock entry");
    return browser.webView;
}

static void searchForEntry(VeinBrowser *browser, VeinBrowser *other, WKWebView *form) {
    command(browser, @"Window", @"Search Tabs…");
    waitFor(^BOOL{ return browser.window.attachedSheet != nil; });
    NSWindow *sheet = browser.window.attachedSheet;
    NSTextField *field = find(sheet.contentView, NSTextField.class, @"Search tabs");
    waitFor(^BOOL{ return field.currentEditor != nil; });
    NSTableView *table = find(sheet.contentView, NSTableView.class, @"Open tabs");
    fill(field, @"Private stock");
    require(table && !table.numberOfRows, "private tab in regular search");
    fill(field, @"Stock entry");
    require(table.numberOfRows == 1 && table.selectedRow == 0, "live page not found");
    [sheet sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:sheet.windowNumber context:nil
        characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36]];
    waitFor(^BOOL{
        return !browser.window.attachedSheet && other.webView == form &&
               form.window == other.window && other.window.firstResponder == form;
    });
}

static void signalSite(WKWebView *view, NSString *path) {
    evaluate(view, [NSString stringWithFormat:
        @"window.statusCode = 0; void fetch('%@', {method:'POST'}).then(r => window.statusCode = r.status)", path]);
    waitFor(^BOOL{ return [evaluate(view, @"window.statusCode") intValue] != 0; });
    require([evaluate(view, @"window.statusCode") intValue] == 204, "fixture rejected checkpoint");
}

static void cancelQuit(VeinBrowser *owner) {
    // NSApp runs a nested modal loop while the quit decision is pending.
    __block BOOL approvedEdit = NO, cancelled = NO;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 10;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
        require(NSProcessInfo.processInfo.systemUptime < deadline, "quit prompts timed out");
        if (!approvedEdit && button(owner, @"Quit Vein")) {
            approvedEdit = YES;
            [button(owner, @"Quit Vein") performClick:nil];
        } else if (button(owner, @"Keep Downloading")) {
            require(approvedEdit && button(owner, @"Cancel Downloads and Quit"), "wrong quit prompt");
            cancelled = YES;
            [timer invalidate];
            [button(owner, @"Keep Downloading") performClick:nil];
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    [NSApp terminate:nil];
    waitFor(^BOOL{ return cancelled && !owner.window.attachedSheet; });
}

static void browse(VeinBrowser *browser) {
    begin(@"restore the interrupted V1 map");
    dismiss(browser, @"Restore Tabs");
    WKWebView *map = browser.webView;
    loaded(map, page(@"/map"), @"Map");
    require(tabs(browser).webViews.count == 2 && tabs(browser).webViews.lastObject == map,
            "wrong V1 selection");
    evaluate(map, @"localStorage.stock = 'regular'");

    begin(@"import folders beside V1 bookmarks");
    importTree(browser, NO);
    editAndExport(browser);

    begin(@"enable local matches with Search Off");
    command(browser, @"Vein", @"Settings…");
    NSPopUpButton *picker = find(browser.window.attachedSheet.contentView, NSPopUpButton.class, @"Search provider");
    require([picker.selectedItem.representedObject isEqual:@"off"], "lost Search Off");
    press(browser, @"Show local address matches");
    dismiss(browser, @"Done");

    begin(@"open edited bookmark and type a draft");
    [tabs(browser) openRequest:nil background:NO];
    startPage(browser);
    WKWebView *form = openEntry(browser);
    evaluate(form, @"history.replaceState(null, '', '#draft')");
    waitFor(^BOOL{ return [browser.addressField.stringValue isEqual:page(draft).absoluteString]; });
    click(form, @"input");
    waitFor(^BOOL{ return [evaluate(form, @"document.activeElement.matches('input')") boolValue]; });
    typeDemo(form);
    NSString *value = @"document.querySelector('input').value";
    waitFor(^BOOL{ return [evaluate(form, value) isEqual:@"demo"]; });

    begin(@"move and pin the live draft");
    command(browser, @"Window", @"Move Tab to New Window");
    VeinBrowser *other = (id)form.window.windowController;
    require(other && other != browser && other.webView == form && browser.webView == map,
            "wrong window after move");
    command(other, @"Window", @"Pin Tab");
    WKWebView *review = [tabs(other) openRequest:[NSURLRequest requestWithURL:page(@"/review")] background:NO];
    loaded(review, page(@"/review"), @"Stock review");

    begin(@"check private storage on the same origin");
    command(other, @"File", @"New Private Window");
    VeinBrowser *private = VeinBrowser.openBrowsers.firstObject;
    require(private.privateBrowsing, "missing private window");
    WKWebView *view = startPage(private);
    [view loadRequest:[NSURLRequest requestWithURL:page(@"/private")]];
    loaded(view, page(@"/private"), @"Private stock");
    require([evaluate(view, @"localStorage.getItem('stock') === null") boolValue], "regular storage leaked");
    evaluate(view, @"localStorage.stock = 'private'");

    begin(@"start the slow download in the map window");
    activate(browser);
    choice = file(@"inventory.csv");
    click(map, @"#save");
    waitFor(^BOOL{ return !choice && find(browser.bottomRows, NSButton.class, @"Cancel inventory.csv") != nil; });

    begin(@"find the moved draft from the map window");
    searchForEntry(browser, other, form);
    require([evaluate(form, value) isEqual:@"demo"], "draft lost in move or search");
    require([evaluate(form, @"localStorage.stock") isEqual:@"regular"], "private storage leaked");

    begin(@"cancel Quit and finish the original transfer");
    // A background launch can switch tabs without a main-window notification.
    // Quit presents its download decision on the most recent browser.
    if (!NSApp.mainWindow) activate(other);
    cancelQuit(other);
    require(VeinBrowser.openBrowsers.count == 3 && other.webView == form && browser.webView == map &&
            private.webView == view && [evaluate(form, value) isEqual:@"demo"], "cancelled Quit lost work");
    signalSite(form, @"/resume");
    waitFor(^BOOL{ return find(browser.bottomRows, NSButton.class, @"Show in Finder inventory.csv") != nil; });
    // The unsaved-edit observer defers its reset until the event has finished.
    evaluate(form, @"document.forms[0].reset(); void setTimeout(() => window.resetDone = true)");
    waitFor(^BOOL{ return [evaluate(form, @"window.resetDone && !document.querySelector('input').value") boolValue]; });
}

static void restart(BOOL interrupted) {
    begin(@"check both restored selections and private separation");
    NSArray<VeinBrowser *> *windows = VeinBrowser.regularWindows;
    require(windows.count == 2 && VeinBrowser.openBrowsers.count == 2, "unexpected restored windows");
    VeinBrowser *front = windows.firstObject, *back = windows.lastObject;
    NSArray<WKWebView *> *strip = tabs(front).webViews;
    require(strip.count == 2 && tabs(back).webViews.count == 2 && tabs(back).webViews.lastObject == back.webView,
            "wrong restored strips");
    loaded(back.webView, page(@"/map"), @"Map");
    require(front.webView == strip[interrupted ? 1 : 0], "wrong front selection");
    loaded(front.webView, interrupted ? page(@"/review") : page(draft), interrupted ? @"Stock review" : @"Stock entry");
    require([evaluate(front.webView, @"localStorage.stock") isEqual:@"regular"], "wrong restored storage");
    // Request counts alone miss a provisional load that has yet to reach
    // the server, or one that WebKit satisfied without contacting it.
    WKWebView *background = strip[interrupted ? 0 : 1];
    WKWebView *city = tabs(back).webViews.firstObject;
    require(!background.URL && !background.loading && !city.URL && !city.loading,
            "background page loaded before selection");

    if (!interrupted) {
        begin(@"verify pin and select one deferred page");
        NSMenu *menu = VeinMenu(front, @"Window");
        [menu update];
        require([menu itemWithTitle:@"Unpin Tab"].enabled, "lost restored pin");
        signalSite(front.webView, @"/select");
        [tabs(front) selectWebView:strip.lastObject];
        loaded(front.webView, page(@"/review"), @"Stock review");
        begin(@"interrupt with Review selected");
        VeinTestMarkPassed();
        _exit(0);
    }

    begin(@"clear visits and site storage with deferred pages");
    require(matches(front, @"Visit 500").count == 1, "missing V1 visit before clear");
    command(front, @"Vein", @"Clear Browsing Data…");
    press(front, @"Browsing history");
    press(front, @"Cookies and site storage");
    press(front, @"Clear Selected…");
    press(front, @"Clear Data");
    waitFor(^BOOL{ return button(front, @"OK") != nil; });
    require(find(front.window.attachedSheet.contentView, NSTextField.class, @"Browsing data cleared") != nil,
            "clear reported a failure");
    dismiss(front, @"OK");
}

void VeinTest(VeinBrowser *browser) {
    IMP picker = imp_implementationWithBlock(^id(id cls) { return [JourneyPicker new]; });
    class_replaceMethod(object_getClass(NSOpenPanel.class), @selector(openPanel), picker, "@@:");
    class_replaceMethod(object_getClass(NSSavePanel.class), @selector(savePanel), picker, "@@:");
    NSString *phase = NSProcessInfo.processInfo.environment[@"DAY_PHASE"];
    if ([phase isEqual:@"upgrade"]) {
        browse(browser);
    } else if ([phase isEqual:@"clean"]) {
        restart(NO);
    } else if ([phase isEqual:@"recover"]) {
        begin(@"accept recovery after interruption");
        dismiss(browser, @"Restore Tabs");
        restart(YES);
    } else {
        begin(@"check a single fresh start page");
        startPage(browser);
        require(VeinBrowser.openBrowsers.count == 1 && tabs(browser).webViews.count == 1,
                "unexpected recovered tabs");
        if ([phase isEqual:@"cleared"]) {
            begin(@"confirm visits and storage are gone but bookmarks still work");
            require(!matches(browser, @"Visit 500").count, "cleared visit still offered");
            WKWebView *view = openEntry(browser);
            require([evaluate(view, @"localStorage.getItem('stock') === null") boolValue], "storage survived clear");
        } else {
            begin(@"import the exported HTML into an empty profile");
            require([phase isEqual:@"reimport"], "unknown launch");
            importTree(browser, YES);
        }
    }
    begin(@"quit cleanly");
    VeinTestMarkPassed();
    [NSApp terminate:nil];
}
