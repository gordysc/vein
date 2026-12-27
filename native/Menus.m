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

// Keep the hook available to dynamically loaded panels even when no
// built-in feature uses it in this configuration.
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
    __weak NSView *opener = view;
    __weak VeinBrowser *owner = browser;
    return ^{
        VeinBrowser *browser = owner;
        NSView *view = opener;
        NSWindow *window = browser.window;
        if (!view || view.window != window || view.hiddenOrHasHiddenAncestor ||
            ![window makeFirstResponder:view]) {
            FocusPage(browser);
        } else if (selection.location != NSNotFound) {
            NSText *editor = [(NSControl *)view currentEditor];
            if (NSMaxRange(selection) <= editor.string.length) editor.selectedRange = selection;
        }
    };
}

@interface VeinMenus : NSObject <VeinFeature, NSMenuItemValidation>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMenu *tabMenu;
@end

@implementation VeinMenus
VEIN_FEATURE(VeinMenus)

static NSMenu *fallbackMenu;

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if (!(self = [super init])) return nil;
    _browser = browser;
    browser.window.autorecalculatesKeyViewLoop = YES;
    browser.addressField.focusRingType = NSFocusRingTypeExterior;
    if (!fallbackMenu) fallbackMenu = NSApp.mainMenu;

    NSMenu *file = VeinMenu(browser, @"File");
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
    _tabMenu = AddSubmenu(window, @"Tabs");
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
    NSApp.windowsMenu = VeinMenu(self.browser, @"Window");
}

- (void)windowWillClose {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self.tabMenu removeAllItems];
    if (NSApp.mainMenu == MainMenu(self.browser)) {
        NSApp.windowsMenu = nil;
        NSApp.servicesMenu = nil;
        NSApp.mainMenu = fallbackMenu;
    }
}

- (VeinTabs *)tabs { return [self.browser featureOfClass:VeinTabs.class]; }
- (VeinNavigation *)navigation { return [self.browser featureOfClass:VeinNavigation.class]; }

- (void)openLocation:(id)sender { [self.browser focusAddress]; }
- (void)newTab:(id)sender { [self.tabs openRequest:nil background:NO]; }
- (void)closeTab:(id)sender { [self.tabs closeWebView:self.browser.webView]; }
- (void)goBack:(id)sender { [self.navigation goBack:sender]; }
- (void)goForward:(id)sender { [self.navigation goForward:sender]; }
- (void)reload:(id)sender { [self.navigation reload:sender]; }
- (void)stop:(id)sender { [self.navigation stop:sender]; }

- (void)switchFocus:(id)sender {
    NSWindow *window = self.browser.window;
    NSResponder *first = window.firstResponder;
    if ([first isKindOfClass:NSView.class] &&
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
    [self.tabs selectWebView:self.tabs.webViews.lastObject];
}

- (void)selectTab:(NSMenuItem *)sender {
    [self.tabs selectWebView:sender.representedObject];
}

- (void)tabsChanged:(NSNotification *)notification {
    if (notification.object != self.tabs) return;
    [self.tabMenu removeAllItems];
    for (WKWebView *view in self.tabs.webViews) {
        NSUInteger index = self.tabMenu.numberOfItems;
        NSUInteger digit = vein_tab_shortcut(index);
        NSString *key = digit ? @(digit).stringValue : @"";
        NSMenuItem *item = VeinAddMenuItem(self.tabMenu, @"Tab", key, digit ? Command : 0,
                                           self, @selector(selectTab:));
        item.representedObject = view;
        item.tag = index + 1;
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(goBack:)) return self.navigation.canGoBack;
    if (item.action == @selector(goForward:)) return self.navigation.canGoForward;
    if (item.action == @selector(reload:)) return self.navigation.canReload;
    if (item.action == @selector(stop:)) return self.navigation.canStop;
    if (item.action == @selector(cycleTab:)) return self.tabs.webViews.count > 1;
    if (item.menu == self.tabMenu) {
        WKWebView *view = item.representedObject;
        NSString *name = view.title.length ? view.title : view.URL.host;
        item.title = [NSString stringWithFormat:@"%ld. %@", item.tag, name ?: @"New Tab"];
        item.state = view == self.browser.webView ? NSControlStateValueOn : NSControlStateValueOff;
    }
    return YES;
}
@end
