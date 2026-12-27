#import "TestApp.h"
#import "Menus.h"
#import "Tabs.h"

// Only fixed failure labels and source lines may reach the CI log.
static void Fail(const char *kind, int line, int caller) {
    if (caller) fprintf(stderr, "Menu %s at line %d from line %d\n", kind, line, caller);
    else fprintf(stderr, "Menu %s at line %d\n", kind, line);
    exit(1);
}

#define CHECK_AT(condition, caller) do { if (!(condition)) Fail("check failed", __LINE__, caller); } while (0)
#define CHECK(condition) CHECK_AT(condition, 0)
#define WAIT_AT(condition, caller) do { \
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6]; \
    while (!(condition)) { \
        if (deadline.timeIntervalSinceNow <= 0) Fail("timeout", __LINE__, caller); \
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; \
    } \
} while (0)
#define WAIT(condition) WAIT_AT(condition, 0)

static NSEvent *Key(NSWindow *window, NSString *key, NSEventModifierFlags flags, unsigned short code) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
        context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:code];
}

#define Shortcut(window, key, flags) ShortcutAt(window, key, flags, __LINE__)
static void ShortcutAt(NSWindow *window, NSString *key, NSEventModifierFlags flags, int caller) {
    CHECK_AT([NSApp.mainMenu performKeyEquivalent:Key(window, key, flags, 0)], caller);
}

#define Evaluate(view, script) EvaluateAt(view, script, __LINE__)
static id EvaluateAt(WKWebView *view, NSString *script, int caller) {
    __block BOOL done = NO;
    __block id value;
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        CHECK_AT(!error, caller);
        value = result;
        done = YES;
    }];
    WAIT_AT(done, caller);
    return value;
}

static id NamedView(NSView *root, Class type, NSString *label) {
    if ([root isKindOfClass:type] && [root.accessibilityLabel isEqual:label]) return root;
    for (NSView *child in root.subviews) {
        id match = NamedView(child, type, label);
        if (match) return match;
    }
    return nil;
}

static NSButton *Button(NSView *root, NSString *label) {
    return NamedView(root, NSButton.class, label);
}

#define Load(view, path) LoadAt(view, path, __LINE__)
static void LoadAt(WKWebView *view, NSString *path, int caller) {
    NSString *origin = NSProcessInfo.processInfo.environment[@"VEIN_TABS_URL"];
    CHECK_AT([origin hasPrefix:@"http://127.0.0.1:"], caller);
    [view loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[origin stringByAppendingString:path]]]];
}

// Wait past the address update that navigation queues on a URL change.
#define ChangeFragment(page, fragment) ChangeFragmentAt(page, fragment, __LINE__)
static void ChangeFragmentAt(WKWebView *page, NSString *fragment, int caller) {
    EvaluateAt(page, [NSString stringWithFormat:@"history.replaceState({}, '', '#%@')", fragment], caller);
    WAIT_AT([page.URL.fragment isEqual:fragment], caller);
    __block BOOL synced = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ synced = YES; });
    WAIT_AT(synced, caller);
}

static void CheckFocus(VeinBrowser *browser) {
    NSWindow *window = browser.window;
    NSTextField *address = browser.addressField;
    Shortcut(window, @"l", NSEventModifierFlagCommand);
    CHECK(address.currentEditor && [address.accessibilityLabel isEqual:@"Address"]);
    CHECK(address.focusRingType != NSFocusRingTypeNone);
    dispatch_block_t unedited = VeinCaptureFocus(browser);
    CHECK([window makeFirstResponder:browser.webView]);
    unedited();
    ChangeFragment(browser.webView, @"unedited");
    CHECK([address.currentEditor.string isEqual:browser.webView.URL.absoluteString]);

    [address.currentEditor selectAll:nil];
    [address.currentEditor insertText:@"exam"];
    address.currentEditor.selectedRange = NSMakeRange(1, 3);
    dispatch_block_t restore = VeinCaptureFocus(browser);
    // A transient panel can bind Escape locally without intercepting page keys.
    NSPanel *dialog = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 180, 60)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
        backing:NSBackingStoreBuffered defer:NO];
    dialog.releasedWhenClosed = NO;
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:dialog action:@selector(performClose:)];
    cancel.keyEquivalent = @"\x1b";
    [dialog.contentView addSubview:cancel];
    [dialog orderFront:nil];
    CHECK([window makeFirstResponder:browser.webView]);
    WAIT([address.stringValue isEqual:browser.webView.URL.absoluteString]);
    CHECK([dialog performKeyEquivalent:Key(dialog, @"\x1b", 0, 53)]);
    CHECK(!dialog.visible);
    restore();
    ChangeFragment(browser.webView, @"restored");
    CHECK([address.currentEditor.string isEqual:@"exam"]);
    CHECK(address.currentEditor && NSEqualRanges(address.currentEditor.selectedRange, NSMakeRange(1, 3)));

    // A separate panel can leave the browser window's first responder intact.
    dispatch_block_t retained = VeinCaptureFocus(browser);
    retained();
    ChangeFragment(browser.webView, @"retained");
    CHECK([address.currentEditor.string isEqual:@"exam"]);

    Shortcut(window, @"l", NSEventModifierFlagCommand);
    ChangeFragment(browser.webView, @"reselected");
    CHECK([address.currentEditor.string isEqual:@"exam"]);
    CHECK(NSEqualRanges(address.currentEditor.selectedRange, NSMakeRange(0, 4)));
    address.currentEditor.selectedRange = NSMakeRange(1, 3);

    // Use another text field in the same window to exercise shared field editors.
    restore = VeinCaptureFocus(browser);
    NSTextField *panel = [NSTextField textFieldWithString:@"Find"];
    [browser.bottomRows addArrangedSubview:panel];
    CHECK([window makeFirstResponder:panel]);
    CHECK(panel.currentEditor && !address.currentEditor);
    dispatch_block_t removed = VeinCaptureFocus(browser);
    [panel removeFromSuperview];
    restore();
    CHECK(address.currentEditor && NSEqualRanges(address.currentEditor.selectedRange, NSMakeRange(1, 3)));
    removed();
    CHECK(window.firstResponder == browser.webView);

    NSString *f6 = [NSString stringWithFormat:@"%C", (unichar)NSF6FunctionKey];
    Shortcut(window, f6, NSEventModifierFlagFunction);
    CHECK(address.currentEditor);
    Shortcut(window, f6, NSEventModifierFlagFunction);
    CHECK(window.firstResponder == browser.webView);
    // A failure panel can replace the page without removing its web view.
    NSButton *retry = [NSButton buttonWithTitle:@"Retry" target:nil action:NULL];
    NSStackView *failure = [NSStackView stackViewWithViews:@[retry]];
    [browser.webView.superview addSubview:failure];
    browser.webView.hidden = YES;
    [browser focusAddress];
    Shortcut(window, f6, NSEventModifierFlagFunction);
    CHECK(window.firstResponder == retry);
    Shortcut(window, f6, NSEventModifierFlagFunction);
    CHECK(address.currentEditor);
    CHECK([window makeFirstResponder:browser.webView]);
    Shortcut(window, f6, NSEventModifierFlagFunction);
    CHECK(window.firstResponder == retry);
    [browser focusAddress];
    browser.webView.hidden = NO;
    [failure removeFromSuperview];
    Shortcut(window, f6, NSEventModifierFlagFunction);
    CHECK(window.firstResponder == browser.webView);
    Evaluate(browser.webView, @"entry.focus(); entry.value = 'abcd'; entry.setSelectionRange(3,3)");
    NSEvent *backspace = Key(window, @"\x7f", 0, 51);
    CHECK(![NSApp.mainMenu performKeyEquivalent:backspace]);
    [window sendEvent:backspace];
    WAIT([Evaluate(browser.webView, @"entry.value") isEqual:@"abd"]);
}

static void CheckSheet(VeinBrowser *browser) {
    NSWindow *window = browser.window;
    NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 160, 80)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
    WKWebView *page = browser.webView;
    [window beginSheet:sheet completionHandler:nil];
    WAIT(window.attachedSheet == sheet);
    for (NSString *key in @[@"t", @"w", @"l"]) {
        [NSApp.mainMenu performKeyEquivalent:Key(window, key, NSEventModifierFlagCommand, 0)];
        CHECK(tabs.webViews.count == 1 && browser.webView == page);
    }
    NSMenu *file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
    [file update];
    CHECK(![file itemWithTitle:@"Open Location…"].enabled && ![file itemWithTitle:@"Close Tab"].enabled);
    // Rebuilding the list while commands are disabled must not erase names
    // or the selection from the accessible menu.
    WKWebView *background = [tabs openRequest:nil background:YES];
    NSMenu *list = [NSApp.windowsMenu itemWithTitle:@"Tabs"].submenu;
    [list update];
    CHECK(list.numberOfItems == 2 && ![list itemAtIndex:0].enabled);
    CHECK([[list itemAtIndex:0].title hasPrefix:@"1. "]);
    CHECK([list itemAtIndex:0].state == NSControlStateValueOn);
    CHECK([list itemAtIndex:1].state == NSControlStateValueOff);
    [tabs closeWebViewWithoutConfirmation:background];
    [window endSheet:sheet];
    WAIT(!window.attachedSheet);
}

// Check for competing shortcuts across features, even if the first
// matching command happens to win in this registration order.
#define CheckShortcut(menu, title, key, flags) CheckShortcutAt(menu, title, key, flags, __LINE__)
static void CheckShortcutAt(NSMenu *menu, NSString *title, NSString *key, NSEventModifierFlags flags, int caller) {
    NSMenuItem *expected = [menu itemWithTitle:title];
    CHECK_AT(expected && !expected.hidden, caller);
    NSUInteger matches = 0;
    for (NSMenuItem *group in NSApp.mainMenu.itemArray) {
        for (NSMenuItem *item in group.submenu.itemArray) {
            if (![item.keyEquivalent.lowercaseString isEqual:key]) continue;
            NSEventModifierFlags modifiers = item.keyEquivalentModifierMask;
            if (![item.keyEquivalent isEqual:key]) modifiers |= NSEventModifierFlagShift;
            if (modifiers != flags) continue;
            CHECK_AT(item == expected, caller);
            matches++;
        }
    }
    CHECK_AT(matches == 1, caller);
}

static BOOL Blocked(NSMenu *menu, NSString *title) {
    NSMenuItem *item = [menu itemWithTitle:title];
    return item && !item.enabled;
}

static void CheckPinnedTabSearch(VeinBrowser *browser) {
    NSWindow *window = browser.window;
    WKWebView *page = browser.webView;
    NSMenu *file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
    NSMenu *bookmarks = [NSApp.mainMenu itemWithTitle:@"Bookmarks"].submenu;
    NSMenu *windows = NSApp.windowsMenu;
    NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    NSEventModifierFlags shifted = cmd | NSEventModifierFlagShift;
    [windows update];
    CheckShortcut(file, @"New Window", @"n", cmd);
    CheckShortcut(file, @"New Private Window", @"n", shifted);
    CheckShortcut(windows, @"Move Tab to New Window", @"n", cmd | NSEventModifierFlagOption);
    CheckShortcut(windows, @"Pin Tab", @"p", shifted);
    CheckShortcut(windows, @"Search Tabs…", @"a", shifted);

    Shortcut(window, @"P", shifted);
    NSButton *pin = Button(browser.topRows, @"Pinned, First, 127.0.0.1");
    CHECK(pin.accessibilitySelected && pin.accessibilityEnabled);
    [file update];
    CHECK([file itemWithTitle:@"Close Pinned Tab"].enabled);
    Shortcut(window, @"l", cmd);
    NSTextField *address = browser.addressField;
    [address.currentEditor insertText:@"draft"];
    address.currentEditor.selectedRange = NSMakeRange(1, 3);
    Shortcut(window, @"A", shifted);
    WAIT(window.attachedSheet);
    NSWindow *sheet = window.attachedSheet;
    NSTextField *query = NamedView(sheet.contentView, NSTextField.class, @"Search tabs");
    NSTableView *results = NamedView(sheet.contentView, NSTableView.class, @"Open tabs");
    WAIT(query.currentEditor);
    // AppKit can expose the active field editor instead of its container.
    id<NSAccessibility> field = NSAccessibilityUnignoredDescendant(query);
    CHECK([field.accessibilityRole isEqual:NSAccessibilityTextFieldRole]);
    CHECK([results.accessibilityRole isEqual:NSAccessibilityTableRole]);
    [sheet.contentView layoutSubtreeIfNeeded];
    CHECK(query.visibleRect.size.height >= query.fittingSize.height);
    CHECK(results.visibleRect.size.height >= results.rowHeight);
    CHECK(results.numberOfRows == 1 && results.selectedRow == 0);
    CHECK(results.accessibilitySelectedRows.count == 1);

    [file update];
    [windows update];
    [bookmarks update];
    // An independent window is allowed. Changes to the sheet's owner are not.
    CHECK([file itemWithTitle:@"New Window"].enabled);
    CHECK(Blocked(file, @"Close Pinned Tab"));
    CHECK(Blocked(windows, @"Unpin Tab"));
    CHECK(Blocked(windows, @"Move Tab to New Window"));
    CHECK(Blocked(bookmarks, @"Import Bookmarks…"));
    CHECK(Blocked(bookmarks, @"Export Bookmarks…"));
    CHECK([sheet performKeyEquivalent:Key(sheet, @"\e", 0, 53)]);
    WAIT(!window.attachedSheet && address.currentEditor);
    CHECK([address.currentEditor.string isEqual:@"draft"]);
    CHECK(NSEqualRanges(address.currentEditor.selectedRange, NSMakeRange(1, 3)));
    CHECK(browser.webView == page && pin.accessibilitySelected);
    Shortcut(window, @"P", shifted);
    CHECK(Button(browser.topRows, @"First").accessibilitySelected);
    CHECK([window makeFirstResponder:page]);
    WAIT([address.stringValue isEqual:page.URL.absoluteString]);
}

static void CheckLongDeferredTitle(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
    WKWebView *page = browser.webView;
    // Restore without navigating. The hostname alone must overflow the button.
    NSURL *url = [NSURL URLWithString:@"http://a-very-long-hostname-that-will-not-fit-in-a-tab.localhost/saved"];
    WKWebView *saved = [tabs restoreURLs:@[url] pinnedCount:0 reusing:nil].firstObject;
    for (NSNumber *pinned in @[@NO, @YES]) {
        [tabs setPinned:pinned.boolValue forWebView:saved];
        [browser.window.contentView layoutSubtreeIfNeeded];
        NSString *prefix = pinned.boolValue ? @"Pinned, Not loaded, " : @"Not loaded, ";
        NSButton *button = Button(browser.topRows, [prefix stringByAppendingString:url.absoluteString]);
        CHECK(button && button.accessibilityEnabled && !button.accessibilitySelected);
        CGFloat width = [url.host sizeWithAttributes:@{NSFontAttributeName:button.font}].width;
        CHECK(button.bounds.size.width > 0 && button.bounds.size.width < width);
        CHECK([button.title isEqual:[@"(Not loaded) " stringByAppendingString:url.host]]);
        CHECK(button.lineBreakMode == NSLineBreakByTruncatingTail);
        // Measure with the actual bezel, font and pin image. Even the
        // truncated button must fit the marker and some of the host.
        NSButtonCell *cell = [button.cell copy];
        cell.title = @"(Not loaded) a…";
        CHECK(cell.cellSize.width <= NSWidth(button.bounds));
        CHECK([button.toolTip isEqual:button.accessibilityLabel]);
        CHECK(!saved.URL && !saved.loading && browser.webView == page);
    }
    [tabs closeWebViewWithoutConfirmation:saved];
}

static NSUInteger SeparatorCount(NSMenu *menu) {
    NSUInteger count = 0;
    for (NSMenuItem *item in menu.itemArray) if (item.separatorItem) count++;
    return count;
}

static void CheckWindowRouting(VeinBrowser *browser) {
    NSMenu *original = NSApp.mainMenu;
    VeinBrowser *other = [VeinBrowser new];
    VeinTabs *tabs = [other featureOfClass:VeinTabs.class];
    [other showWindow:nil];
    // Background test launches have no key window. Deliver the same AppKit
    // notification there without activating the app over the user's desktop.
    void (^activate)(NSWindow *) = ^(NSWindow *window) {
        [window makeKeyAndOrderFront:nil];
        if (!window.mainWindow) {
            [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification
                                                               object:window];
        }
    };
    activate(browser.window);
    NSUInteger separators = SeparatorCount(NSApp.windowsMenu);
    for (int i = 0; i < 3; i++) {
        activate(other.window);
        CHECK(NSApp.mainMenu != original);
        activate(browser.window);
        CHECK(NSApp.mainMenu == original);
        CHECK(SeparatorCount(NSApp.windowsMenu) == separators);
    }
    activate(other.window);
    Shortcut(other.window, @"t", NSEventModifierFlagCommand);
    CHECK(tabs.webViews.count == 2);
    [browser.window miniaturize:nil];
    WAIT(browser.window.miniaturized);
    [other.window close];
    CHECK(NSApp.mainMenu == original && NSApp.windowsMenu);
    VeinTabs *survivor = [browser featureOfClass:VeinTabs.class];
    WKWebView *page = browser.webView;
    for (NSString *key in @[@"w", @"t"]) {
        [original performKeyEquivalent:Key(browser.window, key, NSEventModifierFlagCommand, 0)];
        CHECK(survivor.webViews.count == 1 && browser.webView == page);
    }
    [browser.window deminiaturize:nil];
    WAIT(!browser.window.miniaturized);
    activate(browser.window);
}

void VeinTest(VeinBrowser *browser) {
    NSWindow *window = browser.window;
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    WKWebView *first = browser.webView;
    NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    NSMenu *history = [NSApp.mainMenu itemWithTitle:@"History"].submenu;
    NSMenu *view = [NSApp.mainMenu itemWithTitle:@"View"].submenu;
    NSMenu *list = [[NSApp.mainMenu itemWithTitle:@"Window"].submenu itemWithTitle:@"Tabs"].submenu;
    CHECK(history && view && list);
    NSMenu *edit = [NSApp.mainMenu itemWithTitle:@"Edit"].submenu;
    CHECK([edit itemWithTitle:@"Redo"].action == @selector(redo:));
    CHECK([edit itemWithTitle:@"Redo"].target == nil);
    CHECK([[edit itemWithTitle:@"Redo"].keyEquivalent isEqual:@"Z"]);
    CHECK([[NSApp.mainMenu itemWithTitle:@"File"].submenu itemWithTitle:@"Close Window"].action == @selector(performClose:));
    CheckSheet(browser);
    CheckWindowRouting(browser);
    CHECK(tabs.webViews.count == 1);
    [window setContentSize:window.contentMinSize];
    browser.addressField.font = [NSFont systemFontOfSize:26];
    [window.contentView layoutSubtreeIfNeeded];
    CHECK(browser.addressField.visibleRect.size.width > 80);
    CHECK(browser.addressField.visibleRect.size.height >= browser.addressField.fittingSize.height);
    [window makeFirstResponder:first];
    WAIT(!first.loading && [browser isStartPage:first.URL]);
    Load(first, @"/first");
    WAIT(!first.loading && [first.title isEqual:@"First"]);
    WAIT([browser.addressField.stringValue isEqual:first.URL.absoluteString]);
    CheckPinnedTabSearch(browser);
    CheckLongDeferredTitle(browser);
    NSButton *forward = Button(browser.leadingControls, @"Forward");
    CHECK(forward && !forward.accessibilityEnabled);
    WAIT(Button(browser.leadingControls, @"Reload").accessibilityEnabled);
    // Discard the edited fixture tab explicitly. A later navigation in that
    // tab would correctly prompt about unsaved changes when #12 is present.
    WKWebView *form = [tabs openRequest:[NSURLRequest requestWithURL:first.URL] background:NO];
    WAIT(!form.loading && [form.title isEqual:@"First"]);
    WAIT([browser.addressField.stringValue isEqual:form.URL.absoluteString]);
    // Home intentionally discards a draft. Back must resume updating the
    // focused field, even if no other control took focus in between.
    Shortcut(window, @"l", cmd);
    [browser.addressField.currentEditor insertText:@"discard on Home"];
    CHECK([NSApp sendAction:@selector(home:) to:browser from:nil]);
    WAIT(!form.loading && [browser isStartPage:form.URL]);
    CHECK(browser.addressField.currentEditor && !browser.addressField.stringValue.length);
    Shortcut(window, @"[", cmd);
    WAIT(!form.loading && [form.title isEqual:@"First"]);
    WAIT([browser.addressField.currentEditor.string isEqual:form.URL.absoluteString]);

    CheckFocus(browser);
    [browser focusAddress];
    [browser.addressField.currentEditor insertText:@"draft for the form"];
    dispatch_block_t lateRestore = VeinCaptureFocus(browser);
    [tabs closeWebViewWithoutConfirmation:form];
    lateRestore();
    CHECK(browser.webView == first && window.firstResponder == first);
    WAIT([browser.addressField.stringValue isEqual:first.URL.absoluteString]);

    Load(first, @"/second");
    WAIT(!first.loading && [first.title isEqual:@"Second"]);
    WAIT(Button(browser.leadingControls, @"Back").accessibilityEnabled);
    [history update];
    CHECK([history itemWithTitle:@"Back"].enabled && ![history itemWithTitle:@"Forward"].enabled);
    Shortcut(window, @"[", cmd);
    WAIT(!first.loading && [first.title isEqual:@"First"]);
    WAIT(Button(browser.leadingControls, @"Forward").accessibilityEnabled);
    Shortcut(window, @"]", cmd);
    WAIT(!first.loading && [first.title isEqual:@"Second"]);
    Evaluate(first, @"document.title = 'Changed'");
    Shortcut(window, @"r", cmd);
    WAIT(!first.loading && [first.title isEqual:@"Second"]);
    Load(first, @"/left");
    WAIT(first.loading && [first.title isEqual:@"Left"]);
    WAIT(Button(browser.leadingControls, @"Stop").accessibilityEnabled);
    [view update];
    CHECK([view itemWithTitle:@"Stop Loading"].enabled && ![view itemWithTitle:@"Reload Page"].enabled);
    Shortcut(window, @".", cmd);
    WAIT(!first.loading);
    [view update];
    CHECK(![view itemWithTitle:@"Stop Loading"].enabled && [view itemWithTitle:@"Reload Page"].enabled);

    Shortcut(window, @"t", cmd);
    WKWebView *second = browser.webView;
    CHECK(second != first && browser.addressField.currentEditor && tabs.webViews.count == 2);
    Shortcut(window, @"\t", NSEventModifierFlagControl);
    CHECK(browser.webView == first);
    Shortcut(window, @"\x19", NSEventModifierFlagControl | NSEventModifierFlagShift);
    CHECK(browser.webView == second);
    Shortcut(window, @"w", cmd);
    WAIT(tabs.webViews.count == 1 && browser.webView == first);

    // Deliberately overflow the strip. Every live tab must remain discoverable.
    for (int i = 0; i < 9; i++) [tabs openRequest:nil background:YES];
    CHECK(list.numberOfItems == 8);
    Shortcut(window, @"9", cmd);
    CHECK(browser.webView == tabs.webViews.lastObject);
    Shortcut(window, @"1", cmd);
    CHECK(browser.webView == first);
    Shortcut(window, @"8", cmd);
    CHECK(browser.webView == [tabs webViewAtIndex:7]);
    Shortcut(window, @"1", cmd);
    CHECK(browser.webView == first);
    [list update];
    CHECK(list.numberOfItems == 10);
    CHECK([list itemAtIndex:0].state == NSControlStateValueOn);
    CHECK([list itemAtIndex:9].state == NSControlStateValueOff);
    CHECK(Button(browser.topRows, @"Left").accessibilitySelected);
    [list performActionForItemAtIndex:8];
    CHECK(browser.webView == tabs.webViews[8]);
    [tabs moveWebView:first toIndex:2];
    CHECK(list.numberOfItems == 8);
    Shortcut(window, @"3", cmd);
    CHECK(browser.webView == first);
    VeinTestPass(browser);
}
