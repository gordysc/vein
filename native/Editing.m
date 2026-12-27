#import "Editing.h"

typedef NS_ENUM(uint8_t, ContextItem) {
    KeepItem, OpenLinkInTab, RemoveItem
};
extern ContextItem vein_context_item(const char *identifier, size_t length);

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
    // Keep the native target, action and validation. WebKit resolves the
    // actual hit (including frames and <base>) for Copy Link and passes the
    // new-window request through VeinContexts and normal navigation policy.
    for (NSMenuItem *item in menu.itemArray) {
        NSString *identifier = item.identifier ?: @"";
        switch (vein_context_item(identifier.UTF8String,
                                  [identifier lengthOfBytesUsingEncoding:NSUTF8StringEncoding])) {
            case KeepItem:
                break;
            case OpenLinkInTab:
                item.title = @"Open Link in New Tab";
                break;
            case RemoveItem:
                [menu removeItem:item];
                break;
        }
    }
}

@end
