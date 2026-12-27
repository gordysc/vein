#import "TestApp.h"
#import "Tabs.h"
#import <objc/runtime.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Editing check failed on line %d: %s\n", __LINE__, #condition); exit(1); \
} } while (0)

static void Wait(int line, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    while (!ready()) {
        if (deadline.timeIntervalSinceNow < 0) {
            fprintf(stderr, "Timed out waiting for editing check on line %d\n", line);
            exit(1);
        }
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}
#define WAIT(condition) Wait(__LINE__, ^BOOL { return (condition); })

static id Evaluate(WKWebView *view, NSString *script) {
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

static NSMenuItem *Edit(SEL action) {
    NSMenu *edit = [NSApp.mainMenu itemWithTitle:@"Edit"].submenu;
    for (NSMenuItem *item in edit.itemArray) {
        if (item.action == action) {
            CHECK(!item.target);
            return item;
        }
    }
    fprintf(stderr, "Missing edit command %s\n", sel_getName(action));
    exit(1);
}

static void Perform(NSWindow *window, SEL action) {
    NSMenuItem *item = Edit(action);
    // Start at the test window even if another app is active on the Mac.
    CHECK([window.firstResponder tryToPerform:item.action with:item]);
}

static NSMenuItem *Item(NSMenu *menu, NSString *identifier) {
    for (NSMenuItem *item in menu.itemArray) {
        if ([item.identifier isEqual:identifier]) return item;
    }
    return nil;
}

static NSEvent *RightClick(NSView *view, NSPoint location) {
    NSPoint point = [view convertPoint:location toView:nil];
    return [NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:point
        modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber
        context:nil eventNumber:1 clickCount:1 pressure:1];
}

// Trigger WebKit's own hit testing, then dismiss the menu in its tracking loop.
static void ContextMenu(WKWebView *view, CGFloat y, void (^check)(NSMenu *)) {
    __block BOOL done = NO;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    id observer = [center addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil
        usingBlock:^(NSNotification *note) {
            NSMenu *menu = note.object;
            [NSRunLoop.mainRunLoop performInModes:@[NSEventTrackingRunLoopMode, NSDefaultRunLoopMode] block:^{
                [menu cancelTracking];
                check(menu);
                done = YES;
            }];
        }];
    [view rightMouseDown:RightClick(view, NSMakePoint(25, view.flipped ? y : NSHeight(view.bounds) - y))];
    WAIT(done);
    [center removeObserver:observer];
}

static void CheckFieldMenu(NSTextView *editor) {
    CHECK([editor isKindOfClass:NSTextView.class] && editor.selectedRange.length);
    NSMenu *menu = [editor menuForEvent:RightClick(editor, NSMakePoint(4, 4))];
    NSMutableSet *actions = [NSMutableSet set];
    for (NSMenuItem *item in menu.itemArray) {
        CHECK(item.action);
        [actions addObject:NSStringFromSelector(item.action)];
    }
    [actions removeObject:@"pasteAsPlainText:"];
    CHECK([actions isEqual:[NSSet setWithArray:(@[@"cut:", @"copy:", @"paste:"])]]);
}

static void EscapeSheet(NSWindow *window) {
    NSWindow *sheet = window.attachedSheet;
    NSEvent *escape = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:sheet.windowNumber context:nil
        characters:@"\e" charactersIgnoringModifiers:@"\e" isARepeat:NO keyCode:53];
    CHECK([sheet performKeyEquivalent:escape]);
    WAIT(!window.attachedSheet);
}

static void CheckAddress(VeinBrowser *browser, NSPasteboard *board, NSURL *url) {
    NSWindow *window = browser.window;
    [browser focusAddress];
    NSTextView *editor = (NSTextView *)browser.addressField.currentEditor;
    CHECK(editor && window.firstResponder == editor);
    editor.selectedRange = NSMakeRange(0, 0);
    CHECK(![editor validateMenuItem:Edit(@selector(cut:))]);
    CHECK(![editor validateMenuItem:Edit(@selector(copy:))]);
    CHECK([editor validateMenuItem:Edit(@selector(paste:))]);
    Perform(window, @selector(selectAll:));
    CHECK([editor validateMenuItem:Edit(@selector(cut:))]);
    CHECK([editor validateMenuItem:Edit(@selector(copy:))]);

    CheckFieldMenu(editor);
    CHECK([editor readSelectionFromPasteboard:board]);
    CHECK([editor.string isEqual:@"café 東京 🦊"]);
    Perform(window, @selector(undo:));
    CHECK(![editor.string isEqual:@"café 東京 🦊"]);
    Perform(window, @selector(redo:));
    CHECK([editor.string isEqual:@"café 東京 🦊"]);

    [board clearContents];
    NSString *destination = [url.absoluteString stringByAppendingString:@"?pasted=1\n"];
    CHECK([board setString:destination forType:NSPasteboardTypeString]);
    Perform(window, @selector(selectAll:));
    CHECK([editor readSelectionFromPasteboard:board]);
    CHECK([editor.string containsString:@"?pasted=1"]);
    CHECK([Evaluate(browser.webView, @"entry.value") isEqual:@"Changed"]);
    CHECK([browser.webView.URL isEqual:url] && !browser.webView.loading && window.firstResponder == editor);
}

void VeinTest(VeinBrowser *browser) {
    NSString *origin = NSProcessInfo.processInfo.environment[@"VEIN_TABS_URL"];
    NSURL *url = [NSURL URLWithString:[origin stringByAppendingString:@"/first"]];
    CHECK([url.host isEqual:@"127.0.0.1"]);
    WKWebView *view = browser.webView;
    NSWindow *window = browser.window;
    NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
    // Redirect AppKit's paste validation in this test process only.
    Method general = class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard));
    IMP disposable = imp_implementationWithBlock(^NSPasteboard *(__unused id receiver) { return board; });
    IMP original = method_setImplementation(general, disposable);

    WAIT(!view.loading && [browser isStartPage:view.URL]);
    [view loadRequest:[NSURLRequest requestWithURL:url]];
    WAIT(!view.loading && [view.title isEqual:@"First"]);
    Evaluate(view, @"document.head.insertAdjacentHTML('beforeend', '<base href=/docs/nested/>');"
                    "document.body.innerHTML = `<a style='display:block;height:60px' href='../second#section'>Link</a>"
                    "<form><input id=entry value=Original style='height:40px'></form>"
                    "<p id=text>café 東京 🦊</p>`");
    CHECK([window makeFirstResponder:view]);
    ContextMenu(view, 230, ^(NSMenu *menu) {
        CHECK(Item(menu, @"WKMenuItemIdentifierReload"));
        CHECK(!Item(menu, @"WKMenuItemIdentifierCopyLink"));
    });

    Evaluate(view, @"getSelection().selectAllChildren(document.getElementById('text'))");
    NSMenuItem *cut = Edit(@selector(cut:)).copy;
    NSMenuItem *copy = Edit(@selector(copy:)).copy;
    NSMenuItem *paste = Edit(@selector(paste:)).copy;
    // WebKit updates the item asynchronously after checking the selection.
    for (NSMenuItem *item in @[cut, copy, paste]) {
        item.enabled = [view validateUserInterfaceItem:item];
    }
    WAIT(!cut.enabled && copy.enabled && !paste.enabled);

    // WebKit's Services exporter accepts the legacy string type. Read it
    // back via AppKit's modern type on the disposable board.
    CHECK([(id<NSServicesMenuRequestor>)view writeSelectionToPasteboard:board types:@[@"NSStringPboardType"]]);
    CHECK([[board stringForType:NSPasteboardTypeString] isEqual:@"café 東京 🦊"]);
    CGFloat textY = [Evaluate(view, @"document.getElementById('text').getBoundingClientRect().top") doubleValue];
    ContextMenu(view, textY + 8, ^(NSMenu *menu) {
        CHECK(Item(menu, @"WKMenuItemIdentifierCopy").enabled);
        CHECK(!Item(menu, @"WKMenuItemIdentifierPaste").enabled);
        CHECK(!Item(menu, @"WKMenuItemIdentifierSearchWeb"));
    });

    Evaluate(view, @"entry.focus(); entry.setSelectionRange(1, 1)");
    Perform(window, @selector(selectAll:));
    WAIT([Evaluate(view, @"entry.selectionStart === 0 && entry.selectionEnd === entry.value.length") boolValue]);
    for (NSMenuItem *item in @[cut, copy, paste]) {
        item.enabled = [view validateUserInterfaceItem:item];
    }
    WAIT(cut.enabled && copy.enabled && paste.enabled);
    ContextMenu(view, 80, ^(NSMenu *menu) {
        CHECK(Item(menu, @"WKMenuItemIdentifierCopy").enabled);
        CHECK(Item(menu, @"WKMenuItemIdentifierPaste"));
        CHECK(!Item(menu, @"WKMenuItemIdentifierSearchWeb"));
    });
    Evaluate(view, @"entry.select(); document.execCommand('insertText', false, 'Changed')");
    WAIT(view.undoManager.canUndo);
    CHECK(view.undoManager != window.undoManager);
    CHECK([view validateUserInterfaceItem:Edit(@selector(undo:))]);
    CHECK(![view validateUserInterfaceItem:Edit(@selector(redo:))]);

    CheckAddress(browser, board, url);

    CHECK([window makeFirstResponder:view]);
    Perform(window, @selector(undo:));
    WAIT([Evaluate(view, @"entry.value") isEqual:@"Original"]);
    Perform(window, @selector(redo:));
    WAIT([Evaluate(view, @"entry.value") isEqual:@"Changed"]);

    // Simulate an accessibility menu invocation without sending a mouse
    // or key event. Each reload must ask again after a cancelled prompt.
    for (int attempt = 0; attempt < 2; attempt++) {
        NSMenu *menu = [NSMenu new];
        NSEvent *event = RightClick(view, NSMakePoint(25, 230));
        [view willOpenMenu:menu withEvent:event];
        [view reload];
        [view didCloseMenu:menu withEvent:event];
        WAIT(window.attachedSheet != nil);
        [window endSheet:window.attachedSheet returnCode:NSAlertFirstButtonReturn];
        WAIT(!window.attachedSheet && !view.loading);
        CHECK([Evaluate(view, @"entry.value") isEqual:@"Changed"]);
    }

    Evaluate(view, @"entry.form.reset(); entry.blur()");
    ContextMenu(view, 25, ^(NSMenu *menu) {
        CHECK(Item(menu, @"WKMenuItemIdentifierCopyLink").enabled);
        CHECK(!Item(menu, @"WKMenuItemIdentifierDownloadLinkedFile"));
        NSMenuItem *open = Item(menu, @"WKMenuItemIdentifierOpenLinkInNewWindow");
        CHECK([open.title isEqual:@"Open Link in New Tab"] && open.enabled);
        [menu performActionForItemAtIndex:[menu indexOfItem:open]];
    });
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    WAIT(browser.webView != view);
    CHECK(tabs.webViews.count == 2);
    WKWebView *other = browser.webView;
    WAIT(!other.loading && [other.title isEqual:@"Done"]);
    CHECK([other.URL.absoluteString isEqual:[origin stringByAppendingString:@"/docs/second#section"]]);
    CHECK([view.URL isEqual:url]);
    CHECK(other.undoManager != view.undoManager && !other.undoManager.canUndo);
    [other evaluateJavaScript:@"prompt('Sample', 'text')" completionHandler:nil];
    WAIT([window.attachedSheet.firstResponder isKindOfClass:NSTextView.class]);
    NSTextView *prompt = (NSTextView *)window.attachedSheet.firstResponder;
    [prompt selectAll:nil];
    CheckFieldMenu(prompt);
    [window endSheet:window.attachedSheet returnCode:NSAlertSecondButtonReturn];
    WAIT(!window.attachedSheet);

    for (NSString *name in @[@"History", @"Bookmarks"]) {
        NSMenu *menu = [NSApp.mainMenu itemWithTitle:name].submenu;
        NSString *action = [name isEqual:@"History"] ? @"Show All History" : @"Show Bookmarks";
        [menu performActionForItemAtIndex:[menu indexOfItemWithTitle:action]];
        WAIT([window.attachedSheet.firstResponder isKindOfClass:NSTextView.class]);
        NSTextView *filter = (NSTextView *)window.attachedSheet.firstResponder;
        [filter insertText:@"text" replacementRange:filter.selectedRange];
        [filter selectAll:nil];
        CheckFieldMenu(filter);
        EscapeSheet(window);
    }

    NSMenu *bookmarks = [NSApp.mainMenu itemWithTitle:@"Bookmarks"].submenu;
    [bookmarks performActionForItemAtIndex:[bookmarks indexOfItemWithTitle:@"Bookmark This Page…"]];
    WAIT([window.attachedSheet.firstResponder isKindOfClass:NSTextView.class]);
    for (NSString *label in @[@"Title", @"URL"]) {
        NSTextView *field = (NSTextView *)window.attachedSheet.firstResponder;
        CHECK([[(NSTextField *)field.delegate accessibilityLabel] isEqual:label]);
        [field selectAll:nil];
        CheckFieldMenu(field);
        if ([label isEqual:@"Title"]) [field insertTab:nil];
    }
    EscapeSheet(window);

    NSMenu *edit = [NSApp.mainMenu itemWithTitle:@"Edit"].submenu;
    [edit performActionForItemAtIndex:[edit indexOfItemWithTitle:@"Find…"]];
    NSTextView *query = (NSTextView *)window.firstResponder;
    CHECK([query isKindOfClass:NSTextView.class]);
    [query insertText:@"text" replacementRange:query.selectedRange];
    [query selectAll:nil];
    CheckFieldMenu(query);

    method_setImplementation(general, original);
    imp_removeBlock(disposable);
    [board releaseGlobally];
    VeinTestPass(browser);
}
