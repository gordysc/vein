#import "Browser.h"
#import "AddressMatches.h"
#import "Editing.h"
#import "Transfers.h"

static NSMutableArray<Class<VeinFeature>> *featureClasses;
static NSMutableArray<VeinBrowser *> *openWindows;
static WKWebViewConfiguration *regularConfiguration;
static NSMapTable<WKWebsiteDataStore *, WKWebViewConfiguration *> *privateConfigurations;
NSNotificationName const VeinOpenBrowsersDidChangeNotification = @"VeinOpenBrowsersDidChange";

static void DiscardUserContentController(WKUserContentController *controller) {
    if (!controller) return;
    [controller removeAllScriptMessageHandlers];
    [controller removeAllUserScripts];
}

static BOOL IsSharedUserContentController(WKUserContentController *controller) {
    if (!controller) return NO;
    if (regularConfiguration.userContentController == controller) return YES;
    for (WKWebViewConfiguration *configuration in privateConfigurations.objectEnumerator) {
        if (configuration.userContentController == controller) return YES;
    }
    return NO;
}

void VeinMoveRecord(NSMapTable *from, NSMapTable *to, id key) {
    id value = [from objectForKey:key];
    if (!value) return;
    [to setObject:value forKey:key];
    [from removeObjectForKey:key];
}

@implementation VeinScriptHandler {
    Class _feature;
}

- (instancetype)initWithFeatureClass:(Class)feature {
    if ((self = [super init])) _feature = feature;
    return self;
}

- (id)receiver:(WKScriptMessage *)message {
    VeinWebView *view = (VeinWebView *)message.webView;
    return [view.browser featureOfClass:_feature];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    [[self receiver:message] userContentController:controller didReceiveScriptMessage:message];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message
                 replyHandler:(void (^)(id, NSString *))reply {
    id<WKScriptMessageHandlerWithReply> receiver = [self receiver:message];
    if (receiver) [receiver userContentController:controller didReceiveScriptMessage:message replyHandler:reply];
    else reply(nil, nil);
}
@end

// Direct -close bypasses windowShouldClose:. A synchronous observer of
// selection or strip changes must not tear down either half of a move.
@interface VeinWindow : NSWindow
@property(nonatomic) BOOL transferring;
@end
@implementation VeinWindow
- (void)close {
    if (!self.transferring) [super close];
}
@end

static void WindowsChanged(void) {
    [NSNotificationCenter.defaultCenter postNotificationName:VeinOpenBrowsersDidChangeNotification object:nil];
}

static NSStackView *stack(NSUserInterfaceLayoutOrientation orientation, NSArray *views) {
    NSStackView *stack = [NSStackView stackViewWithViews:views];
    stack.orientation = orientation;
    stack.distribution = NSStackViewDistributionFill;
    stack.spacing = orientation == NSUserInterfaceLayoutOrientationVertical ? 0 : 6;
    return stack;
}

@interface VeinBrowser () <NSWindowDelegate, NSTextFieldDelegate>
@end

@implementation VeinBrowser {
    NSView *_page;
    NSHashTable<WKWebView *> *_views;
    WKWebsiteDataStore *_privateDataStore;
}

+ (NSArray<VeinBrowser *> *)openBrowsers {
    return openWindows.copy ?: @[];
}

+ (NSArray<VeinBrowser *> *)regularWindows {
    NSMutableArray *regular = [NSMutableArray array];
    for (VeinBrowser *browser in openWindows) {
        if (!browser.privateBrowsing) [regular addObject:browser];
    }
    return regular.copy;
}

+ (instancetype)openRegularWindow {
    return [self openWindowWithPrivateDataStore:nil];
}

+ (instancetype)openWindowWithPrivateDataStore:(WKWebsiteDataStore *)store {
    NSParameterAssert(!store.persistent);
    VeinBrowser *browser = [[self alloc] initWithPrivateDataStore:store];
    [browser showWindow:nil];
    return browser;
}

+ (void)discardConfigurationForDataStore:(WKWebsiteDataStore *)store {
    if (!store) return;
    WKWebViewConfiguration *configuration = [privateConfigurations objectForKey:store];
    if (!configuration) return;
    [privateConfigurations removeObjectForKey:store];
    DiscardUserContentController(configuration.userContentController);
}

- (void)showWindow:(id)sender {
    if (!self.webView) return;
    if (!openWindows) openWindows = [NSMutableArray array];
    // Explicitly showing an existing browser during session restore can
    // precede app activation, when there is no main-window notification.
    if (openWindows.firstObject != self) {
        [openWindows removeObjectIdenticalTo:self];
        [openWindows insertObject:self atIndex:0];
        WindowsChanged();
        // A list observer can close a destination while it is opening.
        if (![openWindows containsObject:self]) return;
    }
    [super showWindow:sender];
}

- (void)windowDidBecomeMain:(NSNotification *)notification {
    if (openWindows.firstObject == self || ![openWindows containsObject:self]) return;
    [openWindows removeObjectIdenticalTo:self];
    [openWindows insertObject:self atIndex:0];
    WindowsChanged();
}

+ (void)registerFeature:(Class<VeinFeature>)feature {
    if (!featureClasses) featureClasses = [NSMutableArray array];
    [featureClasses addObject:feature];
}

- (instancetype)init {
    return [self initWithPrivateDataStore:nil];
}

- (instancetype)initWithPrivateDataStore:(WKWebsiteDataStore *)store {
    NSWindow *window = [[VeinWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 1080, 720)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                            NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered defer:NO];
    self = [super initWithWindow:window];
    if (!self) return nil;
    _privateDataStore = store;
    _privateBrowsing = store != nil;
    window.delegate = self;
    // AppKit copies window titles into every browser's Window menu. Keep
    // private page titles on the tab strip and use a stable switch target.
    static NSUInteger privateWindowNumber;
    window.title = store ? [NSString stringWithFormat:@"Private Window %lu", ++privateWindowNumber] : @"Vein";
    window.contentMinSize = NSMakeSize(560, 320);
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    [window center];
    [self buildContent];

    _views = [NSHashTable weakObjectsHashTable];
    NSMutableArray *features = [NSMutableArray array];
    for (Class feature in featureClasses) {
        [features addObject:[[feature alloc] initWithBrowser:self]];
    }
    _features = [features copy];
    [self showWebView:[self newWebView]];
    window.initialFirstResponder = _webView;
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(openInitialPage)] && [feature openInitialPage]) {
            return self;
        }
    }
    [self loadStartPage:_webView];
    window.initialFirstResponder = _addressField;
    return self;
}

- (void)buildContent {
    NSButton *home = [NSButton buttonWithImage:
        [NSImage imageWithSystemSymbolName:@"house" accessibilityDescription:@"Start Page"]
                                       target:self action:@selector(home:)];
    home.bordered = NO;
    home.toolTip = @"Start Page";
    [home.widthAnchor constraintEqualToConstant:30].active = YES;
    [home.heightAnchor constraintEqualToConstant:30].active = YES;
    _leadingControls = stack(NSUserInterfaceLayoutOrientationHorizontal, @[home]);
    _trailingControls = stack(NSUserInterfaceLayoutOrientationHorizontal, @[]);
    _addressField = [VeinTextField textFieldWithString:@""];
    _addressField.delegate = self;
    _addressField.placeholderString = @"Enter an address";
    _addressField.bezelStyle = NSTextFieldRoundedBezel;
    _addressField.controlSize = NSControlSizeLarge;
    _addressField.usesSingleLineMode = YES;
    _addressField.lineBreakMode = NSLineBreakByClipping;
    [_addressField setAccessibilityLabel:@"Address"];
    [_addressField setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_addressField setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *toolbar = stack(NSUserInterfaceLayoutOrientationHorizontal,
                                 @[_leadingControls, _addressField, _trailingControls]);
    toolbar.edgeInsets = NSEdgeInsetsMake(8, 12, 10, 12);
    [toolbar.heightAnchor constraintEqualToConstant:48].active = YES;
    _topRows = stack(NSUserInterfaceLayoutOrientationVertical, @[]);
    _bottomRows = stack(NSUserInterfaceLayoutOrientationVertical, @[]);
    _page = [NSView new];
    NSStackView *column = stack(NSUserInterfaceLayoutOrientationVertical,
                                @[_topRows, toolbar, _page, _bottomRows]);
    NSView *content = self.window.contentView;
    [content addSubview:column];
    [NSLayoutConstraint activateConstraints:@[
        [column.topAnchor constraintEqualToAnchor:content.topAnchor],
        [column.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [column.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [column.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
    ]];
    for (NSView *row in column.arrangedSubviews) {
        [row.widthAnchor constraintEqualToAnchor:column.widthAnchor].active = YES;
    }
}

- (id)featureOfClass:(Class)featureClass {
    for (id feature in _features) {
        if ([feature isKindOfClass:featureClass]) return feature;
    }
    return nil;
}

- (WKWebViewConfiguration *)buildConfiguration {
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    if (_privateDataStore) configuration.websiteDataStore = _privateDataStore;
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(configureWebViewConfiguration:)]) {
            [feature configureWebViewConfiguration:configuration];
        }
    }
    if (_privateDataStore) {
        configuration.websiteDataStore = _privateDataStore;
    } else if (configuration.websiteDataStore.isPersistent && !configuration.websiteDataStore.identifier) {
        // Never fall back to WebKit's process-wide default store if no feature assigned one.
        configuration.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    }
    return configuration;
}

- (WKWebViewConfiguration *)sharedConfiguration {
    if (_privateDataStore) {
        if (!privateConfigurations) privateConfigurations = [NSMapTable strongToStrongObjectsMapTable];
        WKWebViewConfiguration *configuration = [privateConfigurations objectForKey:_privateDataStore];
        if (!configuration) {
            configuration = [self buildConfiguration];
            [privateConfigurations setObject:configuration forKey:_privateDataStore];
        }
        return configuration;
    }
    if (!regularConfiguration) regularConfiguration = [self buildConfiguration];
    return regularConfiguration;
}

- (WKWebView *)newWebView {
    return [self newWebViewWithConfiguration:[self sharedConfiguration]];
}

- (WKWebView *)newWebViewWithConfiguration:(WKWebViewConfiguration *)configuration {
    // Apply the window boundary last, independent of feature order. WebKit
    // supplies the opener's configuration for popups, including its store.
    if (_privateDataStore && configuration.websiteDataStore != _privateDataStore) {
        configuration = [configuration copy];
        configuration.websiteDataStore = _privateDataStore;
    }
    VeinWebView *view = [[VeinWebView alloc] initWithFrame:_page.bounds configuration:configuration];
    view.browser = self;
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_views addObject:view];
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(configureWebView:)]) [feature configureWebView:view];
    }
    return view;
}

- (void)hideWebView {
    if (!_webView) return;
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(willHideWebView:)]) [feature willHideWebView:_webView];
    }
    if (!self.privateBrowsing) [_webView removeObserver:self forKeyPath:@"title"];
    [_webView removeFromSuperview];
    _webView = nil;
}

- (void)showWebView:(WKWebView *)view {
    if (view == _webView) return;
    [self hideWebView];
    _webView = view;
    view.frame = _page.bounds;
    [_page addSubview:view];
    if (!self.privateBrowsing) {
        [view addObserver:self forKeyPath:@"title" options:NSKeyValueObservingOptionInitial context:NULL];
    }
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(didShowWebView:)]) [feature didShowWebView:view];
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                       change:(NSDictionary *)change context:(void *)context {
    if (object == _webView && [keyPath isEqualToString:@"title"]) {
        self.window.title = _webView.title.length ? _webView.title : @"Vein";
    } else {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    }
}

- (BOOL)allowsClose {
    for (id<VeinFeature> feature in _features) {
        if (![feature respondsToSelector:@selector(confirmQuit:)] &&
            [feature respondsToSelector:@selector(windowShouldClose)] && ![feature windowShouldClose]) return NO;
    }
    return YES;
}

- (BOOL)hasViewUsingContentController:(WKUserContentController *)controller {
    for (WKWebView *view in _views) {
        if (view.configuration.userContentController == controller) return YES;
    }
    return NO;
}

- (void)closeWebView:(WKWebView *)view {
    if (![_views containsObject:view]) return;
    [_views removeObject:view];
    ((VeinWebView *)view).browser = nil;
    if (view == _webView) [self hideWebView];
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(willCloseWebView:)]) [feature willCloseWebView:view];
    }
    [view stopLoading];
    // Strip script message handlers from non-shared controllers once unused
    // so WebKit can deallocate custom or popup-isolated controllers.
    WKUserContentController *controller = view.configuration.userContentController;
    if (controller && !IsSharedUserContentController(controller)) {
        BOOL inUse = [self hasViewUsingContentController:controller];
        if (!inUse) {
            for (VeinBrowser *browser in openWindows) {
                if (browser != self && [browser hasViewUsingContentController:controller]) {
                    inUse = YES;
                    break;
                }
            }
        }
        if (!inUse) DiscardUserContentController(controller);
    }
}

- (BOOL)canTransferWebView:(WKWebView *)view {
    if (self.privateBrowsing || ![openWindows containsObject:self] || ![_views containsObject:view] ||
        ((VeinWindow *)self.window).transferring || self.window.attachedSheet ||
        view.fullscreenState != WKFullscreenStateNotInFullscreen) return NO;
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(canTransferWebView:)] && ![feature canTransferWebView:view]) return NO;
    }
    return YES;
}

- (BOOL)transferWebView:(WKWebView *)view toBrowser:(VeinBrowser *)destination
             updateTabs:(dispatch_block_t)update {
    if (destination == self || ![self canTransferWebView:view] ||
        ![destination canTransferWebView:destination.webView]) return NO;
    VeinWindow *source = (VeinWindow *)self.window;
    VeinWindow *target = (VeinWindow *)destination.window;
    source.transferring = target.transferring = YES;
    if (view == _webView) [self hideWebView];
    [_views removeObject:view];
    [destination->_views addObject:view];
    ((VeinWebView *)view).browser = destination;
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(transferWebView:toFeature:)]) {
            [feature transferWebView:view toFeature:[destination featureOfClass:feature.class]];
        }
    }
    update();
    source.transferring = target.transferring = NO;
    return YES;
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (((VeinWindow *)sender).transferring) return NO;
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(windowShouldClose)] && ![feature windowShouldClose]) return NO;
    }
    return [VeinTransfers confirmClosing:@[self] quitting:NO reply:^(BOOL allow) {
        // performClose: would ask about the same edits a second time.
        if (allow && self.allowsClose) [sender close];
    }] == NSTerminateNow;
}

- (void)windowWillClose:(NSNotification *)notification {
    // Drop routing ownership before any feature can reenter the app.
    __attribute__((objc_precise_lifetime)) VeinBrowser *owner = self;
    if ([openWindows containsObject:owner]) {
        [openWindows removeObjectIdenticalTo:owner];
        WindowsChanged();
    }
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(windowWillClose)]) [feature windowWillClose];
    }
    for (WKWebView *view in _views.allObjects) [self closeWebView:view];
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(didCloseAllWebViews)]) [feature didCloseAllWebViews];
    }
    if (_privateDataStore && [privateConfigurations objectForKey:_privateDataStore]) {
        BOOL shared = NO;
        for (VeinBrowser *browser in openWindows) {
            if (browser->_privateDataStore == _privateDataStore) {
                shared = YES;
                break;
            }
        }
        if (!shared) [VeinBrowser discardConfigurationForDataStore:_privateDataStore];
    }
}

- (NSURL *)startPage {
    return [NSBundle.mainBundle URLForResource:@"start" withExtension:@"html"];
}

- (BOOL)isStartPage:(NSURL *)url {
    return [self.startPage isEqual:url];
}

- (void)loadStartPage:(WKWebView *)view {
    NSURL *start = self.startPage;
    [view loadFileURL:start allowingReadAccessToURL:start.URLByDeletingLastPathComponent];
}

- (void)prepareForNavigationCommand {
    for (id<VeinFeature> feature in self.features) {
        if ([feature respondsToSelector:@selector(willPerformNavigationCommand)]) {
            [feature willPerformNavigationCommand];
        }
    }
}

- (void)home:(id)sender {
    [self prepareForNavigationCommand];
    _addressField.stringValue = @"";
    [self loadStartPage:_webView];
    [self focusAddress];
}

- (void)openLocation:(id)sender {
    [self focusAddress];
}

- (void)focusAddress {
    [self.window makeFirstResponder:_addressField];
    [_addressField selectText:nil];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (editor.hasMarkedText) return NO;
    VeinAddressMatches *matches = [self featureOfClass:VeinAddressMatches.class];
    if ([matches handleCommand:command]) return YES;
    if (command != @selector(insertNewline:)) return NO;
    [self prepareForNavigationCommand];
    NSString *address = editor.string;
    for (id<VeinFeature> feature in _features) {
        if ([feature respondsToSelector:@selector(submitAddress:)] && [feature submitAddress:address]) {
            [self.window makeFirstResponder:_webView];
            break;
        }
    }
    return YES;
}

@end
