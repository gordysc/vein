#import "TestApp.h"
#import "Tabs.h"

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
    NSPoint point = [view convertPoint:NSMakePoint(25, view.flipped ? y : NSHeight(view.bounds) - y)
                                toView:nil];
    [view rightMouseDown:[NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:point
        modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber
        context:nil eventNumber:1 clickCount:1 pressure:1]];
    WAIT(done);
    [center removeObserver:observer];
}

void VeinTest(VeinBrowser *browser) {
    NSString *origin = NSProcessInfo.processInfo.environment[@"VEIN_TABS_URL"];
    NSURL *url = [NSURL URLWithString:[origin stringByAppendingString:@"/first"]];
    CHECK([url.host isEqual:@"127.0.0.1"]);
    WKWebView *view = browser.webView;
    NSWindow *window = browser.window;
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
    // back via AppKit's modern type without ever using the general pasteboard.
    NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
    CHECK([(id<NSServicesMenuRequestor>)view writeSelectionToPasteboard:board types:@[@"NSStringPboardType"]]);
    CHECK([[board stringForType:NSPasteboardTypeString] isEqual:@"café 東京 🦊"]);
    CGFloat textY = [Evaluate(view, @"document.getElementById('text').getBoundingClientRect().top") doubleValue];
    ContextMenu(view, textY + 8, ^(NSMenu *menu) {
        CHECK(Item(menu, @"WKMenuItemIdentifierCopy").enabled);
        CHECK(!Item(menu, @"WKMenuItemIdentifierPaste").enabled);
        CHECK(!Item(menu, @"WKMenuItemIdentifierSearchWeb"));
    });

    Evaluate(view, @"entry.focus(); entry.select()");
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

    [browser focusAddress];
    NSTextView *editor = (NSTextView *)browser.addressField.currentEditor;
    CHECK(editor && window.firstResponder == editor);
    Perform(window, @selector(selectAll:));
    CHECK([editor readSelectionFromPasteboard:board]);
    [board releaseGlobally];
    CHECK([editor.string isEqual:@"café 東京 🦊"]);
    CHECK([view.URL isEqual:url] && !view.loading && window.firstResponder == editor);
    Perform(window, @selector(undo:));
    CHECK(![editor.string isEqual:@"café 東京 🦊"]);
    Perform(window, @selector(redo:));
    CHECK([editor.string isEqual:@"café 東京 🦊"]);
    CHECK([Evaluate(view, @"entry.value") isEqual:@"Changed"]);

    CHECK([window makeFirstResponder:view]);
    Perform(window, @selector(undo:));
    WAIT([Evaluate(view, @"entry.value") isEqual:@"Original"]);
    Perform(window, @selector(redo:));
    WAIT([Evaluate(view, @"entry.value") isEqual:@"Changed"]);
    Evaluate(view, @"entry.form.reset(); entry.blur()");
    ContextMenu(view, 25, ^(NSMenu *menu) {
        CHECK(Item(menu, @"WKMenuItemIdentifierCopyLink").enabled);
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
    VeinTestPass(browser);
}
