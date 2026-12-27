#import "Tabs.h"
#import "Menus.h"
#import "Trust.h"
#import <QuartzCore/CALayer.h>

extern bool vein_tab_foreground(uint64_t count, bool background);
extern uint64_t vein_tab_after_close(uint64_t count, uint64_t selected, uint64_t closing);
extern uint64_t vein_tab_destination(uint64_t count, int64_t proposed);

NSNotificationName const VeinTabsDidChangeNotification = @"VeinTabsDidChange";
NSNotificationName const VeinTabsDidEndDraggingNotification = @"VeinTabsDidEndDragging";
static const CGFloat tabWidth = 208;
static const CGFloat tabHeight = 30;

@interface VeinTabs ()
@property(nonatomic, readonly, weak) VeinBrowser *browser;
@end

// Keep window identity through menu tracking without retaining closed
// browsers or resolving a stale item by title or position.
@interface VeinWindowItem : NSMenuItem
@property(nonatomic, weak) VeinBrowser *destination;
@end
@implementation VeinWindowItem
@end

@interface VeinMoveCommands : NSObject <NSMenuDelegate, NSMenuItemValidation>
@property(nonatomic, weak) VeinTabs *tabs;
@property(nonatomic, weak) WKWebView *view;
@end

@implementation VeinMoveCommands
- (instancetype)initWithMenu:(NSMenu *)menu tabs:(VeinTabs *)tabs view:(WKWebView *)view {
    if (!(self = [super init])) return nil;
    _tabs = tabs;
    _view = view;
    VeinAddMenuItem(menu, @"Move Tab to New Window", view ? @"" : @"n",
                    view ? 0 : NSEventModifierFlagOption | NSEventModifierFlagCommand,
                    self, @selector(moveToNewWindow:));
    NSString *title = @"Move Tab to Window";
    NSMenu *windows = [[NSMenu alloc] initWithTitle:title];
    windows.delegate = self;
    [menu addItemWithTitle:title action:NULL keyEquivalent:@""].submenu = windows;
    return self;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    for (VeinBrowser *browser in VeinBrowser.regularWindows) {
        if (browser == _tabs.browser) continue;
        NSString *title = [NSString stringWithFormat:@"%ld. %@", menu.numberOfItems + 1, browser.window.title];
        VeinWindowItem *item = [[VeinWindowItem alloc] initWithTitle:title action:@selector(moveToWindow:)
                                                       keyEquivalent:@""];
        item.target = self;
        item.destination = browser;
        [menu addItem:item];
    }
    if (!menu.numberOfItems) [menu addItemWithTitle:@"No Other Windows" action:NULL keyEquivalent:@""];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    VeinBrowser *source = _tabs.browser;
    if (source.window.miniaturized || (!_view && NSApp.keyWindow && NSApp.keyWindow != source.window) ||
        ![source canTransferWebView:_view ?: source.webView]) return NO;
    if (item.action == @selector(moveToNewWindow:)) return YES;
    VeinBrowser *target = ((VeinWindowItem *)item).destination;
    return [target canTransferWebView:target.webView];
}

- (void)moveToNewWindow:(NSMenuItem *)item {
    if ([self validateMenuItem:item]) [_tabs moveWebView:_view ?: _tabs.browser.webView toBrowser:nil];
}

- (void)moveToWindow:(VeinWindowItem *)item {
    VeinBrowser *target = item.destination;
    if (target && [self validateMenuItem:item]) [_tabs moveWebView:_view ?: _tabs.browser.webView toBrowser:target];
}
@end

@class VeinTab;

@interface VeinTabs () <VeinNavigationObserver>
@property(nonatomic, readwrite) BOOL dragging;
- (void)layoutTabs;
- (NSRange)groupForWebView:(WKWebView *)view;
- (NSUInteger)indexOfWebView:(WKWebView *)view;
@end

@interface VeinTabButton : NSButton
@property(nonatomic, weak) VeinTabs *tabs;
@property(nonatomic, weak) WKWebView *view;
@property(nonatomic, weak) VeinTab *owner;
@end

// Tie observations and controls to the live view, never to a strip index.
@interface VeinTab : NSStackView <NSMenuItemValidation>
@property(nonatomic, readonly) WKWebView *view;
@property(nonatomic, readonly) NSStackView *accessories;
@property(nonatomic, readonly) VeinTabButton *button;
@property(nonatomic, readonly) VeinMoveCommands *moves;
@property(nonatomic) NSURL *deferredURL;
@property(nonatomic, copy) NSString *siteHost;
@property(nonatomic) BOOL pinned;
@property(nonatomic) BOOL confirming;
- (NSMenu *)ensureContextMenu;
@end

@implementation VeinTabButton

// Scroll in points, then convert the pointer again in the new document
// coordinates. A stationary pointer at either edge keeps moving the strip.
static void ScrollAtEdge(NSView *strip, NSPoint point, NSTimeInterval elapsed, NSRange group) {
    NSRect visible = strip.visibleRect;
    CGFloat x = [strip convertPoint:point fromView:nil].x;
    // Use elapsed time when layout costs a frame, but limit a stall to
    // less than half a slot so the pointer never skips an entire tab.
    CGFloat step = 720 * MIN(elapsed, 0.1);
    if (x <= NSMinX(visible) + 16) step = -step;
    else if (x < NSMaxX(visible) - 16) return;
    CGFloat left = NSMinX(visible);
    CGFloat limit = step < 0 ? group.location * tabWidth : NSMaxRange(group) * tabWidth - NSWidth(visible);
    if (step < 0 ? left <= limit : left >= limit) return;
    [strip scrollPoint:NSMakePoint(step < 0 ? MAX(limit, left + step) : MIN(limit, left + step), 0)];
}

- (void)mouseDown:(NSEvent *)event {
    NSWindow *window = self.window;
    VeinTabs *tabs = self.tabs;
    // Tracking runs a nested event loop. A popup or pending close can
    // remove this tab or one of its original neighbors.
    NSView *tab = self.superview;
    NSView *strip = tab.superview;
    if (!window || !tabs) return;
    NSHashTable *before = [NSHashTable weakObjectsHashTable];
    @autoreleasepool {
        for (WKWebView *view in tabs.webViews) {
            if (view == self.view) break;
            [before addObject:view];
        }
    }
    __weak WKWebView *selection = tabs.browser.webView;
    NSPoint origin = strip.visibleRect.origin;
    NSPoint point = event.locationInWindow;
    CGFloat grab = [tab convertPoint:point fromView:nil].x;
    CGFloat start = [strip convertPoint:point fromView:nil].x;
    BOOL wasKey = window.keyWindow;
    BOOL dropped = NO;
    NSEventMask mask = NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp;
    NSTimeInterval last = NSProcessInfo.processInfo.systemUptime;
    while (tab.window == window && tab.superview == strip) @autoreleasepool {
        NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - last;
        NSDate *tick = [NSDate dateWithTimeIntervalSinceNow:MAX(0, 1.0 / 60 - elapsed)];
        NSEvent *next = [window nextEventMatchingMask:mask untilDate:tick
                                              inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (tab.window != window || tab.superview != strip || (wasKey && !window.keyWindow)) break;
        if (next.type == NSEventTypeKeyDown) {
            if (next.keyCode != 53) [NSApp postEvent:next atStart:YES];
            break;
        }
        if (next) point = next.locationInWindow;
        dropped = next.type == NSEventTypeLeftMouseUp;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        elapsed = now - last;
        BOOL scroll = elapsed >= 1.0 / 60;
        if (scroll) last = now;
        if (!tabs.dragging) {
            if (dropped) break;
            if (!next || fabs(point.x - event.locationInWindow.x) < 3) continue;
            tabs.dragging = YES;
            mask |= NSEventMaskKeyDown;
            tab.wantsLayer = YES;
            tab.layer.zPosition = 1;
            tab.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
        }
        NSRange group = [tabs groupForWebView:self.view];
        if (!group.length) break;
        if (scroll && !dropped) ScrollAtEdge(strip, point, elapsed, group);
        CGFloat x = [strip convertPoint:point fromView:nil].x - grab;
        x = MAX(group.location * tabWidth, MIN(x, (NSMaxRange(group) - 1) * tabWidth));
        NSUInteger target = vein_tab_destination(tabs.tabCount, lround(x / tabWidth));
        [tabs moveWebView:self.view toIndex:target];
        if (tab.superview != strip) break;
        [tab setFrameOrigin:NSMakePoint(x, 0)];
        if (dropped) break;
    }

    // Select before re-enabling automatic reveal. Otherwise layout can
    // scroll back to the old selection and displace the dropped tab.
    if (dropped && tab.superview == strip) [self sendAction:self.action to:self.target];
    if (tabs.dragging) {
        tab.layer.zPosition = 0;
        tab.layer.backgroundColor = NULL;
        // Escape or dragging back to the starting point undoes the move.
        // Count only surviving predecessors so a close cannot shift the undo.
        if (tab.superview == strip && (!dropped || fabs([strip convertPoint:point fromView:nil].x - start) < 3)) {
            NSUInteger index = 0;
            for (WKWebView *view in tabs.webViews) if ([before containsObject:view]) ++index;
            [tabs moveWebView:self.view toIndex:index];
        }
        tabs.dragging = NO;
        [tabs layoutTabs];
        // If the selected page closed, keep its replacement in view.
        if (!dropped && selection == tabs.browser.webView) [strip scrollPoint:origin];
    }
}

- (BOOL)becomeFirstResponder {
    [self.superview scrollRectToVisible:self.superview.bounds];
    return [super becomeFirstResponder];
}

- (NSMenu *)menu {
    NSMenu *menu = [super menu];
    if (!menu && _owner) {
        menu = [_owner ensureContextMenu];
        super.menu = menu;
    }
    return menu;
}

@end

static NSImage *CloseTabImage(void) {
    static NSImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        image = [NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"Close Tab"];
    });
    return image;
}

static NSImage *PinTabImage(void) {
    static NSImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        image = [NSImage imageWithSystemSymbolName:@"pin.fill" accessibilityDescription:nil];
    });
    return image;
}

@implementation VeinTab {
    NSButton *_close;
    NSMenu *_contextMenu;
    NSMenuItem *_pinItem;
    NSMenuItem *_closePinned;
}

- (instancetype)initWithView:(WKWebView *)view tabs:(VeinTabs *)tabs {
    self = [super initWithFrame:NSMakeRect(0, 0, tabWidth, tabHeight)];
    if (!self) return nil;
    _view = view;
    self.spacing = 3;
    self.edgeInsets = NSEdgeInsetsMake(0, 2, 0, 4);
    self.detachesHiddenViews = NO;
    _button = [VeinTabButton new];
    _button.tabs = tabs;
    _button.view = view;
    _button.owner = self;
    _button.target = self;
    _button.action = @selector(selectTab:);
    _button.bezelStyle = NSBezelStyleAccessoryBarAction;
    [_button setButtonType:NSButtonTypePushOnPushOff];
    _button.lineBreakMode = NSLineBreakByTruncatingTail;
    [_button setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                     forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_button setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _accessories = [NSStackView new];
    _close = [NSButton buttonWithImage:CloseTabImage() target:self action:@selector(closeTab:)];
    _close.bordered = NO;
    _close.toolTip = @"Close Tab";
    [self addArrangedSubview:_button];
    [self addArrangedSubview:_accessories];
    [self addArrangedSubview:_close];
    for (NSString *key in @[@"title", @"URL", @"loading"]) {
        [view addObserver:self forKeyPath:key options:0 context:NULL];
    }
    [self refresh];
    return self;
}

- (NSMenu *)ensureContextMenu {
    if (_contextMenu) return _contextMenu;
    NSMenu *menu = [NSMenu new];
    for (NSString *title in @[@"Move Tab Left", @"Move Tab Right"]) {
        NSMenuItem *item = [menu addItemWithTitle:title action:@selector(moveTab:) keyEquivalent:@""];
        item.target = self;
        item.tag = menu.numberOfItems == 1 ? -1 : 1;
    }
    _pinItem = VeinAddMenuItem(menu, _pinned ? @"Unpin Tab" : @"Pin Tab", @"", 0, self, @selector(togglePin:));
    _closePinned = VeinAddMenuItem(menu, @"Close Pinned Tab", @"", 0, self, @selector(closeTab:));
    _closePinned.hidden = !_pinned;
    VeinTabs *tabs = _button.tabs;
    if (tabs && !tabs.browser.privateBrowsing) {
        [menu addItem:NSMenuItem.separatorItem];
        _moves = [[VeinMoveCommands alloc] initWithMenu:menu tabs:tabs view:_view];
    }
    _contextMenu = menu;
    return menu;
}

- (void)dealloc {
    for (NSString *key in @[@"title", @"URL", @"loading"]) {
        [_view removeObserver:self forKeyPath:key];
    }
}

- (void)setPinned:(BOOL)pinned {
    _pinned = pinned;
    _pinItem.title = pinned ? @"Unpin Tab" : @"Pin Tab";
    _closePinned.hidden = !pinned;
    if (pinned && self.window.firstResponder == _close) [self.window makeFirstResponder:_button];
    _close.hidden = pinned;
    _button.image = pinned ? PinTabImage() : nil;
    _button.imagePosition = pinned ? NSImageLeading : NSNoImage;
    [self refresh];
}

- (NSString *)displayTitle {
    // The strip truncates the tail of long hostnames. Keep the state visible.
    if (_deferredURL) return [NSString stringWithFormat:@"(Not loaded) %@", _deferredURL.host];
    if (_view.title.length) return _view.title;
    NSString *host = _pinned ? _siteHost : (_view.URL.host ?: _siteHost);
    return host.length ? host : @"New Tab";
}

- (void)refresh {
    NSString *title = self.displayTitle;
    _button.title = _view.loading ? [@"… " stringByAppendingString:title] : title;
    NSString *label = _deferredURL ? [@"Not loaded, " stringByAppendingString:_deferredURL.absoluteString] : title;
    _close.accessibilityLabel = [@"Close Tab, " stringByAppendingString:label];
    _button.toolTip = label;
    if (_view.loading) label = [@"Loading " stringByAppendingString:label];
    if (_pinned) {
        label = [@"Pinned, " stringByAppendingString:label];
        if (!_deferredURL && _siteHost.length && ![_siteHost isEqual:title]) {
            label = [label stringByAppendingFormat:@", %@", _siteHost];
        }
        _button.toolTip = label;
    }
    _button.accessibilityLabel = label;
}

// Consume before calling WebKit. Loading and URL observations can run
// synchronously, including when a different navigation wins the race.
- (void)consumeDeferredURL {
    NSURL *url = _deferredURL;
    if (!url) return;
    _deferredURL = nil;
    if (!_view.loading && !_view.URL) {
        self.siteHost = url.host;
        [_view loadRequest:[NSURLRequest requestWithURL:url]];
    }
    [self refresh];
    [NSNotificationCenter.defaultCenter postNotificationName:VeinTabsDidChangeNotification object:_button.tabs];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                       change:(NSDictionary *)change context:(void *)context {
    if (object == _view && _deferredURL && (_view.loading || _view.URL)) [self consumeDeferredURL];
    else if (object == _view) [self refresh];
    else [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (void)selectTab:(id)sender {
    [_button.tabs selectWebView:_view];
}

- (void)closeTab:(id)sender {
    [_button.tabs closeWebView:_view];
}

- (void)togglePin:(id)sender {
    [_button.tabs setPinned:!_pinned forWebView:_view];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action != @selector(moveTab:)) return YES;
    VeinTabs *tabs = _button.tabs;
    NSRange group = [tabs groupForWebView:_view];
    NSUInteger index = [tabs indexOfWebView:_view];
    return index != NSNotFound && NSLocationInRange((NSInteger)index + item.tag, group);
}

- (void)moveTab:(NSMenuItem *)sender {
    VeinTabs *tabs = _button.tabs;
    NSUInteger index = [tabs indexOfWebView:_view];
    if (index == NSNotFound) return;
    [tabs moveWebView:_view toIndex:vein_tab_destination(tabs.tabCount, (int64_t)index + sender.tag)];
}

@end

@implementation VeinTabs {
    VeinMoveCommands *_moves;
    NSMutableArray<VeinTab *> *_tabs;
    NSMapTable<WKWebView *, VeinTab *> *_tabsByView;
    NSArray<WKWebView *> *_cachedWebViews;
    NSUInteger _pinnedCount;
    __weak VeinTab *_selectedTab;
    NSView *_strip;
}

VEIN_FEATURE(VeinTabs)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    self = [super init];
    if (!self) return nil;
    _browser = browser;
    if (!browser.privateBrowsing) {
        _moves = [[VeinMoveCommands alloc] initWithMenu:VeinMenu(browser, @"Window") tabs:self view:nil];
    }
    _tabs = [NSMutableArray array];
    _tabsByView = [[NSMapTable alloc]
        initWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
              valueOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                  capacity:0];
    _strip = [NSView new];
    NSScrollView *scroll = [NSScrollView new];
    scroll.drawsBackground = NO;
    scroll.hasHorizontalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.documentView = _strip;
    CGFloat extra = [NSScroller preferredScrollerStyle] == NSScrollerStyleLegacy ?
        [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy] : 0;
    [scroll.heightAnchor constraintEqualToConstant:tabHeight + extra].active = YES;
    NSButton *add = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus"
                                          accessibilityDescription:@"New Tab"]
                                    target:self action:@selector(newTab:)];
    add.bordered = NO;
    add.toolTip = add.accessibilityLabel = @"New Tab";
    NSStackView *row = [NSStackView stackViewWithViews:@[scroll, add]];
    [browser.topRows addArrangedSubview:row];
    [row.widthAnchor constraintEqualToAnchor:browser.topRows.widthAnchor].active = YES;
    return self;
}

- (NSArray<WKWebView *> *)webViews {
    if (!_cachedWebViews) {
        NSMutableArray<WKWebView *> *views = [NSMutableArray arrayWithCapacity:_tabs.count];
        for (VeinTab *tab in _tabs) [views addObject:tab.view];
        _cachedWebViews = [views copy];
    }
    return _cachedWebViews;
}

- (NSUInteger)tabCount {
    return _tabs.count;
}

- (WKWebView *)webViewAtIndex:(NSUInteger)index {
    return index < _tabs.count ? _tabs[index].view : nil;
}

- (BOOL)containsWebView:(WKWebView *)view {
    return [self tabForView:view] != nil;
}

- (NSUInteger)indexOfWebView:(WKWebView *)view {
    VeinTab *tab = [self tabForView:view];
    return tab ? [_tabs indexOfObjectIdenticalTo:tab] : NSNotFound;
}

- (void)setDragging:(BOOL)dragging {
    if (_dragging == dragging) return;
    _dragging = dragging;
    if (!dragging) {
        [NSNotificationCenter.defaultCenter postNotificationName:VeinTabsDidEndDraggingNotification
                                                          object:self];
    }
}

- (VeinTab *)tabForView:(WKWebView *)view {
    return view ? [_tabsByView objectForKey:view] : nil;
}

- (NSStackView *)accessoriesForWebView:(WKWebView *)view {
    return [self tabForView:view].accessories;
}

- (NSString *)titleForWebView:(WKWebView *)view {
    return [self tabForView:view].displayTitle ?: @"New Tab";
}

- (NSURL *)deferredURLForWebView:(WKWebView *)view {
    return [self tabForView:view].deferredURL;
}

- (NSUInteger)pinnedCount {
    return _pinnedCount;
}

- (BOOL)isPinnedWebView:(WKWebView *)view {
    return [self tabForView:view].pinned;
}

- (NSRange)groupForWebView:(WKWebView *)view {
    VeinTab *tab = [self tabForView:view];
    if (!tab) return NSMakeRange(0, 0);
    return tab.pinned ? NSMakeRange(0, _pinnedCount) : NSMakeRange(_pinnedCount, _tabs.count - _pinnedCount);
}

- (void)placeTab:(VeinTab *)tab pinned:(BOOL)pinned {
    if (tab.pinned == pinned) return;
    [_tabs removeObjectIdenticalTo:tab];
    if (tab.pinned) _pinnedCount--;
    [_tabs insertObject:tab atIndex:_pinnedCount];
    if (pinned) _pinnedCount++;
    _cachedWebViews = nil;
    tab.pinned = pinned;
}

- (void)setPinned:(BOOL)pinned forWebView:(WKWebView *)view {
    VeinTab *tab = [self tabForView:view];
    if (!tab || tab.pinned == pinned) return;
    [self placeTab:tab pinned:pinned];
    [self tabsChanged];
    NSResponder *focus = _browser.window.firstResponder;
    if ([focus isKindOfClass:NSView.class] && [(NSView *)focus isDescendantOf:tab]) {
        [tab scrollRectToVisible:tab.bounds];
    }
}

- (void)updateSelectionForTab:(VeinTab *)tab {
    if (_selectedTab && _selectedTab != tab) {
        _selectedTab.button.state = NSControlStateValueOff;
        _selectedTab.button.accessibilitySelected = NO;
    }
    _selectedTab = tab;
    if (tab) {
        if (tab.button.state != NSControlStateValueOn) tab.button.state = NSControlStateValueOn;
        if (!tab.button.accessibilitySelected) tab.button.accessibilitySelected = YES;
        if (!self.dragging) [tab scrollRectToVisible:tab.bounds];
    }
}

- (void)layoutTabs {
    NSSize size = NSMakeSize(tabWidth * _tabs.count, tabHeight);
    if (!NSEqualSizes(_strip.frame.size, size)) [_strip setFrameSize:size];
    CGFloat x = 0;
    WKWebView *current = _browser.webView;
    VeinTab *selectedTab = nil;
    for (VeinTab *tab in _tabs) {
        if (tab.frame.origin.x != x || tab.frame.origin.y != 0) {
            [tab setFrameOrigin:NSMakePoint(x, 0)];
        }
        x += tabWidth;
        if (tab.view == current) selectedTab = tab;
    }
    [self updateSelectionForTab:selectedTab];
}

- (void)tabsChanged {
    [self layoutTabs];
    [NSNotificationCenter.defaultCenter postNotificationName:VeinTabsDidChangeNotification object:self];
}

- (BOOL)appendView:(WKWebView *)view background:(BOOL)background {
    BOOL foreground = vein_tab_foreground(_tabs.count, background);
    VeinTab *tab = [[VeinTab alloc] initWithView:view tabs:self];
    [_tabs addObject:tab];
    [_tabsByView setObject:tab forKey:view];
    _cachedWebViews = nil;
    [_strip addSubview:tab];
    if (foreground && _browser.webView != view) [self selectWebView:view];
    return foreground;
}

- (void)didShowWebView:(WKWebView *)view {
    // The browser creates the initial view before asking for a startup page.
    VeinTab *tab = [self tabForView:view];
    if (!tab) {
        [self appendView:view background:NO];
        [self tabsChanged];
    } else {
        [tab consumeDeferredURL];
        [self updateSelectionForTab:tab];
    }
}

- (NSArray<WKWebView *> *)restoreURLs:(NSArray<NSURL *> *)urls
                         pinnedCount:(NSUInteger)count reusing:(WKWebView *)initial {
    NSMutableArray *views = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *url in urls) {
        VeinTab *tab = initial ? [self tabForView:initial] : nil;
        if (!tab) {
            [self appendView:[_browser newWebView] background:YES];
            tab = _tabs.lastObject;
        }
        initial = nil;
        tab.deferredURL = url;
        BOOL pinned = views.count < count;
        if (tab.pinned != pinned) [self placeTab:tab pinned:pinned];
        else [tab refresh];
        [views addObject:tab.view];
    }
    // Lay out the strip and rebuild menus just once, even at the session limit.
    [self tabsChanged];
    return views;
}

- (void)newTab:(id)sender {
    [self openRequest:nil background:NO];
}

- (WKWebView *)insertRequest:(NSURLRequest *)request background:(BOOL)background {
    WKWebView *view = [_browser newWebView];
    BOOL foreground = [self appendView:view background:background];
    if (request) {
        [view loadRequest:request];
    } else {
        [_browser loadStartPage:view];
        if (foreground) [_browser focusAddress];
    }
    return view;
}

- (WKWebView *)openRequest:(NSURLRequest *)request background:(BOOL)background {
    WKWebView *view = [self insertRequest:request background:background];
    [self tabsChanged];
    return view;
}

- (WKWebView *)openWithConfiguration:(WKWebViewConfiguration *)configuration background:(BOOL)background {
    WKWebView *view = [_browser newWebViewWithConfiguration:configuration];
    [self appendView:view background:background];
    [self tabsChanged];
    return view;
}

// Keep a destination for the first load even if it fails. Once there's
// a document, its title must never be paired with a provisional host.
- (void)webView:(WKWebView *)view willAllowNavigationAction:(WKNavigationAction *)action {
    if (view.backForwardList.currentItem || view.title.length) return;
    VeinTab *tab = [self tabForView:view];
    tab.siteHost = action.request.URL.host;
    if (tab.pinned) [tab refresh];
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    VeinTab *tab = [self tabForView:view];
    VeinTrust *trust = [_browser featureOfClass:VeinTrust.class];
    tab.siteHost = [trust committedURLForWebView:view].host;
    if (tab.pinned) [tab refresh];
}

- (BOOL)webView:(WKWebView *)view handleModifiedClick:(WKNavigationAction *)action {
    // WebKit reports a button mask (left 1, right 2, middle 4). A new-window
    // action can replay in its destination view and must not open another tab.
    if (action.navigationType != WKNavigationTypeLinkActivated ||
        action.sourceFrame.webView != view ||
        (!(action.modifierFlags & NSEventModifierFlagCommand) && action.buttonNumber != 4) ||
        ![VeinTrust isWebURL:action.request.URL]) return NO;
    if ([self tabForView:view]) [self openRequest:action.request background:YES];
    return YES;
}

- (void)selectWebView:(WKWebView *)view {
    VeinTab *tab = [self tabForView:view];
    if (!tab) return;
    if (_browser.webView == view) {
        // Restore can select the already-visible startup placeholder.
        [tab consumeDeferredURL];
        [self updateSelectionForTab:tab];
        return;
    }
    // End the previous edit before navigation reads the new history item.
    if (_browser.addressField.currentEditor) [_browser.window makeFirstResponder:nil];
    [_browser showWebView:view];
    // A recovery panel may have hidden the page and focused its action.
    if (!view.hidden) [_browser.window makeFirstResponder:view];
}

- (void)moveWebView:(WKWebView *)view toIndex:(NSUInteger)index {
    NSRange group = [self groupForWebView:view];
    if (!group.length || index >= _tabs.count) return;
    index = MAX(group.location, MIN(index, NSMaxRange(group) - 1));
    VeinTab *tab = [self tabForView:view];
    if (_tabs[index] == tab) return;
    [_tabs removeObjectIdenticalTo:tab];
    [_tabs insertObject:tab atIndex:index];
    _cachedWebViews = nil;
    [self tabsChanged];
}

- (BOOL)canTransferWebView:(WKWebView *)view {
    VeinTab *tab = [self tabForView:view];
    return tab && !tab.confirming;
}

- (BOOL)moveWebView:(WKWebView *)view toBrowser:(VeinBrowser *)destination {
    VeinBrowser *source = _browser;
    if (![source canTransferWebView:view] || destination == source) return NO;
    WKWebView *placeholder = nil;
    if (!destination) {
        destination = [VeinBrowser new];
        placeholder = destination.webView;
        [destination showWindow:nil];
    } else {
        if (![destination canTransferWebView:destination.webView]) return NO;
        if (destination.window.miniaturized) [destination.window deminiaturize:nil];
        if (![VeinBrowser.regularWindows containsObject:destination]) return NO;
        [destination showWindow:nil];
    }
    // Bringing a window forward can synchronously close it or change
    // either selection. Recheck ownership before detaching anything.
    VeinTabs *target = [destination featureOfClass:VeinTabs.class];
    VeinTab *tab = [self tabForView:view];
    // Only the original, unused start page belongs to this operation.
    // Another command may have claimed the window while it was opening.
    if (placeholder && (destination.webView != placeholder || target.tabCount != 1 ||
        [target isPinnedWebView:placeholder] || destination.addressField.stringValue.length ||
        placeholder.canGoBack || (placeholder.URL && ![destination isStartPage:placeholder.URL]))) return NO;

    BOOL moved = target && tab && [source transferWebView:view toBrowser:destination updateTabs:^{
        NSUInteger index = [self->_tabs indexOfObjectIdenticalTo:tab];
        [tab removeFromSuperview];
        [self->_tabs removeObjectAtIndex:index];
        [self->_tabsByView removeObjectForKey:view];
        if (tab.pinned) self->_pinnedCount--;
        if (self->_selectedTab == tab) self->_selectedTab = nil;
        self->_cachedWebViews = nil;
        tab.button.tabs = target;
        tab.moves.tabs = target;
        [target->_tabs insertObject:tab atIndex:tab.pinned ? target->_pinnedCount : target->_tabs.count];
        [target->_tabsByView setObject:tab forKey:view];
        if (tab.pinned) target->_pinnedCount++;
        target->_cachedWebViews = nil;
        [target->_strip addSubview:tab];
        if (!source.webView) {
            if (self->_tabs.count) [self selectWebView:self->_tabs[MIN(index, self->_tabs.count - 1)].view];
            else [self insertRequest:nil background:NO];
        }
        [target selectWebView:view];
        if (placeholder) [destination closeWebView:placeholder];
        [self tabsChanged];
        [target tabsChanged];
    }];
    if (!moved && placeholder && [destination canTransferWebView:placeholder]) {
        [destination.window performClose:nil];
    }
    return moved;
}

- (void)closeWebView:(WKWebView *)view {
    VeinTab *tab = [self tabForView:view];
    if (!tab || tab.confirming) return;
    for (id feature in _browser.features) {
        if (![feature conformsToProtocol:@protocol(VeinTabClosePolicy)]) continue;
        tab.confirming = YES;
        __weak VeinTabs *weakSelf = self;
        [feature confirmCloseWebView:view completion:^(BOOL allow) {
            tab.confirming = NO;
            if (allow) [weakSelf closeWebViewWithoutConfirmation:view];
        }];
        return;
    }
    [self closeWebViewWithoutConfirmation:view];
}

- (void)closeWebViewWithoutConfirmation:(WKWebView *)view {
    VeinTab *tab = [self tabForView:view];
    if (!tab) return;
    NSUInteger closing = [_tabs indexOfObjectIdenticalTo:tab];
    if (closing == NSNotFound) return;
    VeinTab *selectedTab = [self tabForView:_browser.webView];
    NSUInteger selected = selectedTab ? [_tabs indexOfObjectIdenticalTo:selectedTab] : NSNotFound;
    NSUInteger count = _tabs.count;
    NSUInteger next = vein_tab_after_close(count, selected, closing);
    WKWebView *nextView = (next < count && next != selected) ? _tabs[next].view : nil;
    [tab removeFromSuperview];
    [_tabs removeObjectAtIndex:closing];
    [_tabsByView removeObjectForKey:view];
    if (tab.pinned) _pinnedCount--;
    if (_selectedTab == tab) _selectedTab = nil;
    _cachedWebViews = nil;
    if (next == count) {
        [self insertRequest:nil background:NO];
    } else if (nextView) {
        [self selectWebView:nextView];
    }
    [_browser closeWebView:view];
    [self tabsChanged];
}

- (void)willCloseWebView:(WKWebView *)view {
    // The browser holds background views weakly. Keep them all alive through
    // windowWillClose so every feature receives its per-view teardown.
    VeinTab *tab = [self tabForView:view];
    if (tab) {
        [tab removeFromSuperview];
        [_tabs removeObjectIdenticalTo:tab];
        [_tabsByView removeObjectForKey:view];
        if (tab.pinned) _pinnedCount--;
        if (_selectedTab == tab) _selectedTab = nil;
        _cachedWebViews = nil;
    }
}

@end
