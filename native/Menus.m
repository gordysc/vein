#import "Menus.h"
#import "Navigation.h"
#import "Tabs.h"
#import <objc/runtime.h>

extern uint64_t vein_tab_shortcut(uint64_t index);
extern uint64_t vein_cycle_tab(uint64_t count, uint64_t selected, bool backwards);

static const NSEventModifierFlags Command = NSEventModifierFlagCommand;
static const NSEventModifierFlags Shift = NSEventModifierFlagShift;

NSMenuItem *VeinAddMenuItem(NSMenu *menu, NSString *title, NSString *key,
                            NSEventModifierFlags modifiers, id target, SEL action) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    item.keyEquivalentModifierMask = modifiers;
    item.target = target;
    return item;
}

static NSMenu *AddSubmenu(NSMenu *parent, NSString *title) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    [parent addItemWithTitle:title action:NULL keyEquivalent:@""].submenu = menu;
    return menu;
}

// Create the tree on first use. Other features may register before this one.
// A menu and all its explicit action targets belong to just one browser.
static NSMenu *MainMenu(VeinBrowser *browser) {
    static char menuKey;
    NSMenu *root = objc_getAssociatedObject(browser, &menuKey);
    if (!root) {
        root = [[NSMenu alloc] initWithTitle:@"Main Menu"];
        for (NSString *title in @[@"Vein", @"File", @"Edit", @"View", @"History",
                                 @"Bookmarks", @"Window", @"Help"]) {
            AddSubmenu(root, title);
        }
        objc_setAssociatedObject(browser, &menuKey, root, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return root;
}

NSMenu *VeinMenu(VeinBrowser *browser, NSString *title) {
    return [MainMenu(browser) itemWithTitle:title].submenu;
}

// A native failure panel can hide WebKit while retaining its history.
// Stay inside the page container and skip the entire hidden view tree.
static NSButton *FirstPageAction(NSView *view) {
    if (view.hidden) return nil;
    if ([view isKindOfClass:NSButton.class] && [(NSButton *)view isEnabled]) return (NSButton *)view;
    for (NSView *child in view.subviews) {
        NSButton *action = FirstPageAction(child);
        if (action) return action;
    }
    return nil;
}

static void FocusPage(VeinBrowser *browser) {
    NSView *target = browser.webView;
    if (target.hidden) target = FirstPageAction(target.superview);
    if (!target || ![browser.window makeFirstResponder:target]) [browser focusAddress];
}

// The integration test links this hook dynamically, even when the build
// has no panel features that reference it yet.
__attribute__((used))
dispatch_block_t VeinCaptureFocus(VeinBrowser *browser) {
    NSResponder *first = browser.window.firstResponder;
    NSView *view = [first isKindOfClass:NSView.class] ? (NSView *)first : nil;
    NSRange selection = NSMakeRange(NSNotFound, 0);
    // The field editor is shared between controls. Remember its owner.
    if ([first isKindOfClass:NSTextView.class] && [(NSTextView *)first isFieldEditor]) {
        NSTextView *editor = (NSTextView *)first;
        if ([editor.delegate isKindOfClass:NSControl.class]) {
            view = (NSControl *)editor.delegate;
            selection = editor.selectedRange;
        }
    }
    VeinNavigation *navigation = [browser featureOfClass:VeinNavigation.class];
    NSString *draft = view == browser.addressField && navigation.editing
        ? [browser.addressField.currentEditor.string copy] : nil;
    __weak WKWebView *page = browser.webView;
    NSURL *url = page.URL;
    __weak NSView *opener = view;
    __weak VeinBrowser *owner = browser;
    return ^{
        VeinBrowser *browser = owner;
        NSView *view = opener;
        NSWindow *window = browser.window;
        // Never put the previous page's draft over a new destination.
        BOOL changed = draft && (page != browser.webView || !(page.URL == url || [page.URL isEqual:url]));
        if (changed || !view || view.window != window || view.hiddenOrHasHiddenAncestor ||
            ![window makeFirstResponder:view]) {
            FocusPage(browser);
        } else if (selection.location != NSNotFound) {
            NSTextView *editor = (NSTextView *)[(NSControl *)view currentEditor];
            if (draft) {
                // A programmatic replacement alone leaves navigation free
                // to overwrite the draft on the next WebKit update.
                editor.string = draft;
                [editor didChangeText];
            }
            if (NSMaxRange(selection) <= editor.string.length) editor.selectedRange = selection;
        }
    };
}

@interface VeinTabMenu : NSMenu
@end

@implementation VeinTabMenu
- (void)update {
    [self.delegate menuNeedsUpdate:self];
    [super update];
}
@end

@interface VeinMenus : NSObject <VeinFeature, NSMenuDelegate, NSMenuItemValidation>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMenu *tabMenu;
@end

@implementation VeinMenus {
    BOOL _tabMenuFullSynced;
}
VEIN_FEATURE(VeinMenus)

static NSMenu *fallbackMenu;

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if (!(self = [super init])) return nil;
    _browser = browser;
    browser.window.autorecalculatesKeyViewLoop = YES;
    browser.addressField.focusRingType = NSFocusRingTypeExterior;
    if (!fallbackMenu) fallbackMenu = NSApp.mainMenu;

    NSMenu *file = VeinMenu(browser, @"File");
    VeinAddMenuItem(file, @"New Window", @"n", Command, self, @selector(newWindow:));
    VeinAddMenuItem(file, @"New Tab", @"t", Command, self, @selector(newTab:));
    VeinAddMenuItem(file, @"Open Location…", @"l", Command, self, @selector(openLocation:));
    [file addItem:NSMenuItem.separatorItem];
    VeinAddMenuItem(file, @"Close Tab", @"w", Command, self, @selector(closeTab:));
    VeinAddMenuItem(file, @"Close Window", @"W", Command | Shift, nil, @selector(performClose:));

    NSMenu *edit = VeinMenu(browser, @"Edit");
    VeinAddMenuItem(edit, @"Undo", @"z", Command, nil, @selector(undo:));
    VeinAddMenuItem(edit, @"Redo", @"Z", Command | Shift, nil, @selector(redo:));
    [edit addItem:NSMenuItem.separatorItem];
    VeinAddMenuItem(edit, @"Cut", @"x", Command, nil, @selector(cut:));
    VeinAddMenuItem(edit, @"Copy", @"c", Command, nil, @selector(copy:));
    VeinAddMenuItem(edit, @"Paste", @"v", Command, nil, @selector(paste:));
    VeinAddMenuItem(edit, @"Select All", @"a", Command, nil, @selector(selectAll:));

    NSMenu *view = VeinMenu(browser, @"View");
    VeinAddMenuItem(view, @"Reload Page", @"r", Command, self, @selector(reload:));
    VeinAddMenuItem(view, @"Stop Loading", @".", Command, self, @selector(stop:));
    NSString *f6 = [NSString stringWithFormat:@"%C", (unichar)NSF6FunctionKey];
    VeinAddMenuItem(view, @"Move Focus Between Page and Address Bar", f6, 0, self, @selector(switchFocus:));

    NSMenu *history = VeinMenu(browser, @"History");
    VeinAddMenuItem(history, @"Back", @"[", Command, self, @selector(goBack:));
    VeinAddMenuItem(history, @"Forward", @"]", Command, self, @selector(goForward:));

    NSMenu *window = VeinMenu(browser, @"Window");
    VeinAddMenuItem(window, @"Minimize", @"m", Command, nil, @selector(performMiniaturize:));
    VeinAddMenuItem(window, @"Zoom", @"", 0, nil, @selector(performZoom:));
    [window addItem:NSMenuItem.separatorItem];
    VeinAddMenuItem(window, @"Show Previous Tab", @"\x19", NSEventModifierFlagControl | Shift,
                    self, @selector(cycleTab:));
    VeinAddMenuItem(window, @"Show Next Tab", @"\t", NSEventModifierFlagControl,
                    self, @selector(cycleTab:));
    VeinAddMenuItem(window, @"Show Last Tab", @"9", Command, self, @selector(lastTab:));
    VeinAddMenuItem(window, @"Pin Tab", @"P", Command | Shift, self, @selector(togglePin:));
    _tabMenu = [[VeinTabMenu alloc] initWithTitle:@"Tabs"];
    [window addItemWithTitle:@"Tabs" action:NULL keyEquivalent:@""].submenu = _tabMenu;
    _tabMenu.delegate = self;
    [window addItem:NSMenuItem.separatorItem];
    VeinAddMenuItem(window, @"Bring All to Front", @"", 0, nil, @selector(arrangeInFront:));

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(activate:) name:NSWindowDidBecomeMainNotification
                 object:browser.window];
    [center addObserver:self selector:@selector(tabsChanged:) name:VeinTabsDidChangeNotification
                 object:nil];
    return self;
}

// A browser can launch in the background before AppKit has a main window.
- (void)didShowWebView:(WKWebView *)view {
    if (NSApp.mainMenu == fallbackMenu) [self activate:nil];
}

- (void)activate:(NSNotification *)notification {
    NSMenu *root = MainMenu(self.browser);
    if (NSApp.mainMenu == root) return;
    NSMenu *app = VeinMenu(self.browser, @"Vein");
    // Append after feature registration, below Settings and other app items.
    if ([app indexOfItemWithTarget:NSApp andAction:@selector(terminate:)] == -1) {
        if (app.numberOfItems) [app addItem:NSMenuItem.separatorItem];
        AddSubmenu(app, @"Services");
        [app addItem:NSMenuItem.separatorItem];
        VeinAddMenuItem(app, @"Hide Vein", @"h", Command, NSApp, @selector(hide:));
        VeinAddMenuItem(app, @"Hide Others", @"h", Command | NSEventModifierFlagOption,
                        NSApp, @selector(hideOtherApplications:));
        VeinAddMenuItem(app, @"Show All", @"", 0, NSApp, @selector(unhideAllApplications:));
        [app addItem:NSMenuItem.separatorItem];
        VeinAddMenuItem(app, @"Quit Vein", @"q", Command, NSApp, @selector(terminate:));
    }
    for (NSMenuItem *item in root.itemArray) item.hidden = !item.submenu.numberOfItems;
    NSApp.mainMenu = root;
    NSApp.servicesMenu = [app itemWithTitle:@"Services"].submenu;
    NSMenu *windows = VeinMenu(self.browser, @"Window");
    NSApp.windowsMenu = windows;
    // AppKit inserts another separator before its window list each time
    // an existing menu is registered again.
    for (NSInteger i = windows.numberOfItems - 1; i > 0; i--) {
        if ([windows itemAtIndex:i].separatorItem && [windows itemAtIndex:i - 1].separatorItem) {
            [windows removeItemAtIndex:i];
        }
    }
}

- (void)windowWillClose {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    _tabMenuFullSynced = NO;
    [self.tabMenu removeAllItems];
    if (NSApp.mainMenu == MainMenu(self.browser)) {
        // A minimized browser may never receive a became-main notification.
        for (VeinBrowser *browser in VeinBrowser.openBrowsers) {
            VeinMenus *menus = [browser featureOfClass:VeinMenus.class];
            if (menus) {
                [menus activate:nil];
                return;
            }
        }
        NSApp.windowsMenu = nil;
        NSApp.servicesMenu = nil;
        NSApp.mainMenu = fallbackMenu;
    }
}

- (VeinTabs *)tabs { return [self.browser featureOfClass:VeinTabs.class]; }
- (VeinNavigation *)navigation { return [self.browser featureOfClass:VeinNavigation.class]; }

- (void)openLocation:(id)sender {
    // Command-L selects the draft without ending the current edit.
    NSText *editor = self.browser.addressField.currentEditor;
    if (editor) [editor selectAll:nil];
    else [self.browser focusAddress];
}

- (void)newWindow:(id)sender { [VeinBrowser openRegularWindow]; }
- (void)newTab:(id)sender { [self.tabs openRequest:nil background:NO]; }
- (void)togglePin:(id)sender {
    WKWebView *view = self.browser.webView;
    [self.tabs setPinned:![self.tabs isPinnedWebView:view] forWebView:view];
}
- (void)closeTab:(id)sender {
    NSWindow *key = NSApp.keyWindow;
    if (self.browser.window.attachedSheet) return;
    if (key && key != self.browser.window) {
        if (![key.windowController isKindOfClass:VeinBrowser.class]) [key performClose:sender];
        return;
    }
    if (!self.browser.window.miniaturized) [self.tabs closeWebView:self.browser.webView];
}
- (void)goBack:(id)sender { [self.navigation goBack:sender]; }
- (void)goForward:(id)sender { [self.navigation goForward:sender]; }
- (void)reload:(id)sender { [self.navigation reload:sender]; }
- (void)stop:(id)sender { [self.navigation stop:sender]; }

- (void)switchFocus:(id)sender {
    NSWindow *window = self.browser.window;
    NSResponder *first = window.firstResponder;
    if ([first isKindOfClass:NSView.class] && ![(NSView *)first isHiddenOrHasHiddenAncestor] &&
        [(NSView *)first isDescendantOf:self.browser.webView.superview]) {
        [self.browser focusAddress];
    } else {
        FocusPage(self.browser);
    }
}

- (void)cycleTab:(NSMenuItem *)sender {
    NSArray *views = self.tabs.webViews;
    NSUInteger selected = [views indexOfObjectIdenticalTo:self.browser.webView];
    NSUInteger index = vein_cycle_tab(views.count, selected, sender.keyEquivalentModifierMask & Shift);
    if (index < views.count) [self.tabs selectWebView:views[index]];
}

- (void)lastTab:(id)sender {
    VeinTabs *tabs = self.tabs;
    NSUInteger count = tabs.tabCount;
    if (count) [tabs selectWebView:[tabs webViewAtIndex:count - 1]];
}

- (void)selectTab:(NSMenuItem *)sender {
    [self.tabs selectWebView:sender.representedObject];
}

- (void)selectTabAtIndex:(NSUInteger)index {
    WKWebView *view = [self.tabs webViewAtIndex:index];
    if (view) [self.tabs selectWebView:view];
}

- (void)selectTab1:(id)sender { [self selectTabAtIndex:0]; }
- (void)selectTab2:(id)sender { [self selectTabAtIndex:1]; }
- (void)selectTab3:(id)sender { [self selectTabAtIndex:2]; }
- (void)selectTab4:(id)sender { [self selectTabAtIndex:3]; }
- (void)selectTab5:(id)sender { [self selectTabAtIndex:4]; }
- (void)selectTab6:(id)sender { [self selectTabAtIndex:5]; }
- (void)selectTab7:(id)sender { [self selectTabAtIndex:6]; }
- (void)selectTab8:(id)sender { [self selectTabAtIndex:7]; }

- (void)syncTabMenuLimit:(NSUInteger)maxItems {
    VeinTabs *tabs = self.tabs;
    NSUInteger count = MIN(tabs.tabCount, maxItems);
    NSMenu *menu = self.tabMenu;
    while ((NSUInteger)menu.numberOfItems > count) {
        [menu removeItemAtIndex:menu.numberOfItems - 1];
    }
    for (NSUInteger i = 0; i < count; i++) {
        WKWebView *view = [tabs webViewAtIndex:i];
        if (i < (NSUInteger)menu.numberOfItems) {
            NSMenuItem *item = [menu itemAtIndex:i];
            if (item.representedObject != view) item.representedObject = view;
            if (item.tag != (NSInteger)(i + 1)) item.tag = (NSInteger)(i + 1);
        } else {
            NSUInteger digit = vein_tab_shortcut(i);
            NSString *key = digit ? @(digit).stringValue : @"";
            NSMenuItem *item = VeinAddMenuItem(menu, @"Tab", key, digit ? Command : 0,
                                               self, @selector(selectTab:));
            item.representedObject = view;
            item.tag = (NSInteger)(i + 1);
        }
    }
}

- (void)tabsChanged:(NSNotification *)notification {
    if (notification.object != self.tabs) return;
    [self syncTabMenuLimit:8];
    _tabMenuFullSynced = self.tabs.tabCount <= 8;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu != self.tabMenu || _tabMenuFullSynced) return;
    [self syncTabMenuLimit:NSUIntegerMax];
    _tabMenuFullSynced = YES;
}

- (BOOL)menuHasKeyEquivalent:(NSMenu *)menu forEvent:(NSEvent *)event
                      target:(id *)target action:(SEL *)action {
    if (menu != self.tabMenu) return NO;
    NSEventModifierFlags mask = NSEventModifierFlagCommand | NSEventModifierFlagShift |
                                NSEventModifierFlagOption | NSEventModifierFlagControl;
    if ((event.modifierFlags & mask) != Command) return NO;
    NSString *chars = event.charactersIgnoringModifiers;
    if (chars.length != 1) return NO;
    unichar ch = [chars characterAtIndex:0];
    if (ch < '1' || ch > '8') return NO;
    NSUInteger index = (NSUInteger)(ch - '1');
    if (vein_tab_shortcut(index) != index + 1 || index >= self.tabs.tabCount) return NO;
    const SEL selectors[8] = {
        @selector(selectTab1:), @selector(selectTab2:), @selector(selectTab3:), @selector(selectTab4:),
        @selector(selectTab5:), @selector(selectTab6:), @selector(selectTab7:), @selector(selectTab8:),
    };
    *target = self;
    *action = selectors[index];
    return YES;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(newWindow:)) return YES;
    VeinTabs *tabs = self.tabs;
    if (item.menu == self.tabMenu) {
        WKWebView *view = item.representedObject;
        NSString *prefix = [tabs isPinnedWebView:view] ? @"Pinned, " : @"";
        item.title = [NSString stringWithFormat:@"%ld. %@%@", item.tag, prefix, [tabs titleForWebView:view]];
        item.state = view == self.browser.webView ? NSControlStateValueOn : NSControlStateValueOff;
    }
    NSWindow *key = NSApp.keyWindow;
    BOOL otherWindow = key && key != self.browser.window;
    if (item.action == @selector(togglePin:)) {
        item.title = [tabs isPinnedWebView:self.browser.webView] ? @"Unpin Tab" : @"Pin Tab";
    }
    if (item.action == @selector(closeTab:)) {
        NSString *title = [tabs isPinnedWebView:self.browser.webView] ? @"Close Pinned Tab" : @"Close Tab";
        item.title = otherWindow && !self.browser.window.attachedSheet ? @"Close" : title;
    }
    if (self.browser.window.attachedSheet) return NO;
    if (otherWindow) {
        return item.action == @selector(closeTab:) &&
               ![key.windowController isKindOfClass:VeinBrowser.class] &&
               (key.styleMask & NSWindowStyleMaskClosable);
    }
    if (self.browser.window.miniaturized) return NO;
    if (item.action == @selector(goBack:)) return self.navigation.canGoBack;
    if (item.action == @selector(goForward:)) return self.navigation.canGoForward;
    if (item.action == @selector(reload:)) return self.navigation.canReload;
    if (item.action == @selector(stop:)) return self.navigation.canStop;
    if (item.action == @selector(cycleTab:)) return tabs.tabCount > 1;
    return YES;
}
@end
