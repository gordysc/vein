#import "TestApp.h"
#import "Menus.h"
#import "Tabs.h"

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Menu check failed on line %d: %s\n", __LINE__, #condition); exit(1); \
} } while (0)

#define WAIT(condition) do { \
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6]; \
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

static void Shortcut(NSWindow *window, NSString *key, NSEventModifierFlags flags) {
    CHECK([NSApp.mainMenu performKeyEquivalent:Key(window, key, flags, 0)]);
}

static id Evaluate(WKWebView *view, NSString *script) {
    __block BOOL done = NO;
    __block id value;
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        CHECK(!error);
        value = result;
        done = YES;
    }];
    WAIT(done);
    return value;
}

static NSButton *Button(NSView *root, NSString *label) {
    if ([root isKindOfClass:NSButton.class] && [root.accessibilityLabel isEqual:label]) return (id)root;
    for (NSView *child in root.subviews) {
        NSButton *button = Button(child, label);
        if (button) return button;
    }
    return nil;
}

static void Load(WKWebView *view, NSString *path) {
    NSString *origin = NSProcessInfo.processInfo.environment[@"VEIN_TABS_URL"];
    CHECK([origin hasPrefix:@"http://127.0.0.1:"]);
    [view loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[origin stringByAppendingString:path]]]];
}

static void CheckFocus(VeinBrowser *browser) {
    NSWindow *window = browser.window;
    NSTextField *address = browser.addressField;
    Shortcut(window, @"l", NSEventModifierFlagCommand);
    CHECK(address.currentEditor && [address.accessibilityLabel isEqual:@"Address"]);
    CHECK(address.focusRingType != NSFocusRingTypeNone);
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
    CHECK([dialog performKeyEquivalent:Key(dialog, @"\x1b", 0, 53)]);
    CHECK(!dialog.visible);
    restore();
    CHECK(address.currentEditor && NSEqualRanges(address.currentEditor.selectedRange, NSMakeRange(1, 3)));

    // Use another text field in the same window to exercise shared field editors.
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

static void CheckWindowRouting(VeinBrowser *browser) {
    NSMenu *original = NSApp.mainMenu;
    VeinBrowser *other = [VeinBrowser new];
    VeinTabs *tabs = [other featureOfClass:VeinTabs.class];
    // Tests need not activate the app or take keyboard focus from the desktop.
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center postNotificationName:NSWindowDidBecomeMainNotification object:other.window];
    CHECK(NSApp.mainMenu != original);
    Shortcut(other.window, @"t", NSEventModifierFlagCommand);
    CHECK(tabs.webViews.count == 2);
    [center postNotificationName:NSWindowDidBecomeMainNotification object:browser.window];
    CHECK(NSApp.mainMenu == original);
    [other.window close];
    CHECK(NSApp.mainMenu == original);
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
    NSButton *forward = Button(browser.leadingControls, @"Forward");
    CHECK(forward && !forward.accessibilityEnabled);
    WAIT(Button(browser.leadingControls, @"Reload").accessibilityEnabled);
    // Discard the edited fixture tab explicitly. A later navigation in that
    // tab would correctly prompt about unsaved changes when #12 is present.
    WKWebView *form = [tabs openRequest:[NSURLRequest requestWithURL:first.URL] background:NO];
    WAIT(!form.loading && [form.title isEqual:@"First"]);
    WAIT([browser.addressField.stringValue isEqual:form.URL.absoluteString]);
    CheckFocus(browser);
    [tabs closeWebViewWithoutConfirmation:form];
    CHECK(browser.webView == first);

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
    Shortcut(window, @"9", cmd);
    CHECK(browser.webView == tabs.webViews.lastObject);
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
    Shortcut(window, @"3", cmd);
    CHECK(browser.webView == first);
    VeinTestPass(browser);
}
