#import "Editing.h"
#import "Browser.h"

typedef NS_ENUM(uint8_t, ContextItem) {
    KeepItem, RemoveItem, OpenLinkInTab, OpenImageInTab, OpenFrameInTab, OpenMediaInTab
};
extern ContextItem vein_context_item(const char *identifier, size_t length);

// The shared field editor delegates to the control it is editing. Keep
// AppKit's clipboard commands but leave search to explicit submission.
static NSMenu *ClipboardMenu(NSMenu *menu) {
    NSMenu *edits = [NSMenu new];
    for (NSMenuItem *item in menu.itemArray) {
        SEL action = item.action;
        if (action == @selector(cut:) || action == @selector(copy:) ||
            action == @selector(paste:) || action == @selector(pasteAsPlainText:)) {
            [edits addItem:item.copy];
        }
    }
    return edits;
}

@implementation VeinTextField

- (NSMenu *)textView:(NSTextView *)view menu:(NSMenu *)menu
            forEvent:(NSEvent *)event atIndex:(NSUInteger)index {
    return ClipboardMenu(menu);
}

@end

@implementation VeinSearchField

- (NSMenu *)textView:(NSTextView *)view menu:(NSMenu *)menu
            forEvent:(NSEvent *)event atIndex:(NSUInteger)index {
    return ClipboardMenu(menu);
}

@end

@implementation VeinWebView {
    NSUndoManager *_pageUndo;
}

// WebKit normally registers edits with the window. Give each tab its own
// history and handle the nil-target Edit commands while the page has focus.
- (NSUndoManager *)undoManager {
    if (!_pageUndo) _pageUndo = [NSUndoManager new];
    return _pageUndo;
}

- (void)undo:(id)sender {
    [self.undoManager undo];
}

- (void)redo:(id)sender {
    [self.undoManager redo];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    BOOL undo = item.action == @selector(undo:);
    if (!undo && item.action != @selector(redo:)) return [super validateUserInterfaceItem:item];

    NSUndoManager *history = self.undoManager;
    if ([(id)item isKindOfClass:NSMenuItem.class]) {
        [(NSMenuItem *)item setTitle:undo ? history.undoMenuItemTitle : history.redoMenuItemTitle];
    }
    return undo ? history.canUndo : history.canRedo;
}

- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event {
    [super willOpenMenu:menu withEvent:event];
    // An accessibility action can open the page menu without a pointer or
    // key event. Allow another leave prompt just as a right-click would.
    VeinBrowser *browser = (VeinBrowser *)self.window.windowController;
    if ([browser isKindOfClass:VeinBrowser.class] && browser.webView == self) {
        [browser prepareForNavigationCommand];
    }

    // Keep the native target, action and validation. WebKit resolves the
    // actual hit (including frames and <base>) for Copy Link and passes the
    // new-window request through VeinContexts and normal navigation policy.
    for (NSMenuItem *item in menu.itemArray) {
        NSString *identifier = item.identifier ?: @"";
        switch (vein_context_item(identifier.UTF8String,
                                  [identifier lengthOfBytesUsingEncoding:NSUTF8StringEncoding])) {
            case KeepItem:
                break;
            case RemoveItem:
                [menu removeItem:item];
                break;
            case OpenLinkInTab:
                item.title = @"Open Link in New Tab";
                break;
            case OpenImageInTab:
                item.title = @"Open Image in New Tab";
                break;
            case OpenFrameInTab:
                item.title = @"Open Frame in New Tab";
                break;
            case OpenMediaInTab:
                item.title = @"Open Media in New Tab";
                break;
        }
    }
}

@end
