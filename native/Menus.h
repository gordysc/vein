#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// Available during initWithBrowser: regardless of feature registration order.
// Titles: Vein, File, Edit, View, History, Bookmarks, Window, Help.
// Use the returned submenu directly for separators, submenus or dynamic items.
NSMenu *VeinMenu(VeinBrowser *browser, NSString *title);

// Pass @"" and 0 for no shortcut, nil target for the responder chain.
// Explicit targets must outlive their items and can implement validateMenuItem:.
NSMenuItem *VeinAddMenuItem(NSMenu *menu, NSString *title, NSString *key,
                            NSEventModifierFlags modifiers, id _Nullable target, SEL action);

// Capture before opening a transient UI. Invoke the returned block after
// dismissal (including Escape) to restore the opener or the active page.
dispatch_block_t VeinCaptureFocus(VeinBrowser *browser);

NS_ASSUME_NONNULL_END
