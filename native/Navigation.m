#import "Navigation.h"
#import "Trust.h"

NSNotificationName const VeinUserInteraction = @"VeinUserInteraction";
NSNotificationName const VeinNavigationRequested = @"VeinNavigationRequested";

static void NavigationRequested(WKWebView *view) {
    [NSNotificationCenter.defaultCenter postNotificationName:VeinNavigationRequested object:view];
}

typedef NS_ENUM(uint8_t, AddressKind) {
    Rejected, ExplicitURL, BareHost, SearchTerms
};
extern AddressKind vein_address_kind(const uint8_t *, size_t);

typedef struct {
    bool loading;
    bool has_entry;
    bool editing;
} Snapshot;

typedef struct {
    bool reload;
    bool stop;
    bool update_address;
} Controls;
extern Controls vein_navigation_controls(const Snapshot *view);

static AddressKind Classify(NSString *input) {
    NSData *bytes = [input dataUsingEncoding:NSUTF8StringEncoding];
    return vein_address_kind(bytes.bytes, bytes.length);
}

static BOOL CanOpen(NSURL *url) {
    return [VeinTrust isWebURL:url] && !url.user && !url.password && url.port.integerValue <= 65535;
}

// WebKit normalizes these components on its document URLs. A history
// change to a different origin always needs a new document to commit.
static BOOL SameOrigin(NSURL *a, NSURL *b) {
    if (!a || !b) return NO;
    if (a == b) return YES;
    return [a.scheme isEqual:b.scheme] && [a.host isEqual:b.host] &&
        ((!a.port && !b.port) || [a.port isEqual:b.port]);
}

static NSURL *ParseAddress(NSString *input, AddressKind kind) {
    if (kind == BareHost) input = [@"https://" stringByAppendingString:input];
    else if (kind != ExplicitURL) return nil;
    NSURL *url = [NSURL URLWithString:input];
    return CanOpen(url) ? url : nil;
}

static NSURL *DisplayURL(NSURL *url) {
    if (![VeinTrust isWebURL:url]) return nil;
    if (!url.user && !url.password) return url;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    parts.user = nil;
    parts.password = nil;
    return parts.URL;
}

static NSImage *NavigationSymbol(NSString *name, NSString *label) {
    return [NSImage imageWithSystemSymbolName:name accessibilityDescription:label];
}

static NSImage *BackSymbol(void) {
    static NSImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ image = NavigationSymbol(@"chevron.backward", @"Back"); });
    return image;
}

static NSImage *ForwardSymbol(void) {
    static NSImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ image = NavigationSymbol(@"chevron.forward", @"Forward"); });
    return image;
}

static NSImage *StopSymbol(void) {
    static NSImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ image = NavigationSymbol(@"xmark", @"Stop"); });
    return image;
}

static NSImage *ReloadSymbol(void) {
    static NSImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ image = NavigationSymbol(@"arrow.clockwise", @"Reload"); });
    return image;
}

static void SetAction(NSButton *button, NSImage *image, NSString *label, SEL action) {
    button.image = image;
    button.accessibilityLabel = label;
    button.toolTip = label;
    button.action = action;
}

static void *NavigationContext = &NavigationContext;

// Keep the last displayed history entry separate from a user request.
// WebKit can move currentItem before a Back/Forward load commits.
@interface VeinAddress : NSObject
@property(nonatomic) NSURL *committed;
@property(nonatomic) NSURL *submitted;
@property(nonatomic) WKNavigation *request;
@property(nonatomic) BOOL showingRequest;
@property(nonatomic) WKNavigation *loadingDocument;
@property(nonatomic) WKBackForwardListItem *item;
@property(nonatomic) WKBackForwardListItem *interruptedItem;
@property(nonatomic) NSURL *interruptedURL;
@property(nonatomic) NSURL *beforeTraversal;
@property(nonatomic) WKNavigationAction *decidingTraversal;
@property(nonatomic) NSURL *allowedTraversalURL;
@property(nonatomic) WKNavigation *traversal;
@property(nonatomic) NSURL *traversalURL;
@property(nonatomic) BOOL failed;
@end

@implementation VeinAddress
@end

@interface VeinNavigation () <VeinNavigationObserver>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, VeinAddress *> *addresses;
@property(nonatomic, weak) WKWebView *observedView;
@property(nonatomic, readwrite, nullable) NSURL *visibleDocumentURL;
@property(nonatomic) NSButton *back;
@property(nonatomic) NSButton *forward;
@property(nonatomic) NSButton *refresh;
@property(nonatomic) NSProgressIndicator *spinner;
@property(nonatomic) BOOL backEnabled;
@property(nonatomic) BOOL forwardEnabled;
@property(nonatomic) BOOL refreshEnabled;
@property(nonatomic) BOOL showingStop;
@property(nonatomic) BOOL spinnerActive;
@property(nonatomic) BOOL syncPending;
@property(nonatomic) BOOL editing;
@end

@implementation VeinNavigation
VEIN_FEATURE(VeinNavigation)

- (NSButton *)button {
    NSButton *button = [NSButton new];
    button.bezelStyle = NSBezelStyleToolbar;
    button.imagePosition = NSImageOnly;
    button.target = self;
    [self.browser.leadingControls addArrangedSubview:button];
    return button;
}

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _addresses = [NSMapTable weakToStrongObjectsMapTable];
        _back = [self button];
        _forward = [self button];
        _refresh = [self button];
        SetAction(_back, BackSymbol(), @"Back", @selector(goBack:));
        SetAction(_forward, ForwardSymbol(), @"Forward", @selector(goForward:));
        SetAction(_refresh, ReloadSymbol(), @"Reload", @selector(reload:));
        _back.enabled = _forward.enabled = _refresh.enabled = NO;
        _spinner = [NSProgressIndicator new];
        _spinner.style = NSProgressIndicatorStyleSpinning;
        _spinner.controlSize = NSControlSizeSmall;
        _spinner.displayedWhenStopped = NO;
        _spinner.accessibilityLabel = @"Loading";
        _spinner.hidden = YES;
        [browser.leadingControls addArrangedSubview:_spinner];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(textChanged:)
            name:NSControlTextDidChangeNotification object:browser.addressField];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(editingEnded:)
            name:NSControlTextDidEndEditingNotification object:browser.addressField];
    }
    return self;
}

+ (NSURL *)URLForAddress:(NSString *)address {
    NSString *input = [address stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return ParseAddress(input, Classify(input));
}

- (id<VeinSearchProvider>)searchProvider {
    for (id feature in self.browser.features) {
        if ([feature conformsToProtocol:@protocol(VeinSearchProvider)]) return feature;
    }
    return nil;
}

- (BOOL)submitAddress:(NSString *)address {
    NSString *input = [address stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    AddressKind kind = Classify(input);
    NSURL *url = nil;
    if (kind == SearchTerms) {
        url = [self.searchProvider searchURLForTerms:input];
    } else {
        url = ParseAddress(input, kind);
        if (!url && input.length && [self.searchProvider respondsToSelector:@selector(showInvalidAddressMessage)]) {
            [self.searchProvider showInvalidAddressMessage];
        }
    }
    return url && [self submitURL:url];
}

- (BOOL)submitURL:(NSURL *)url {
    if (![self openURL:url]) return NO;
    [NSNotificationCenter.defaultCenter postNotificationName:VeinUserInteraction object:self.browser.webView];
    return YES;
}

- (BOOL)openURL:(NSURL *)url {
    if (!CanOpen(url)) return NO;
    WKWebView *view = self.browser.webView;
    WKNavigation *request = [view loadRequest:[NSURLRequest requestWithURL:url]];
    if (!request) return NO;
    NavigationRequested(view);
    VeinAddress *address = [self.addresses objectForKey:view];
    address.request = request;
    address.showingRequest = YES;
    address.submitted = url;
    address.failed = NO;
    [self scheduleSync];
    return YES;
}

- (BOOL)canGoBack { return self.browser.webView.canGoBack; }
- (BOOL)canGoForward { return self.browser.webView.canGoForward; }

- (Controls)controls {
    WKWebView *view = self.browser.webView;
    Snapshot snapshot = {
        .loading = view.loading,
        .has_entry = view.backForwardList.currentItem != nil,
        .editing = self.editing && self.browser.addressField.currentEditor != nil
    };
    return vein_navigation_controls(&snapshot);
}

- (BOOL)canReload { return self.controls.reload; }
- (BOOL)canStop { return self.controls.stop; }

- (void)goBack:(id)sender {
    if (!self.canGoBack) return;
    [self.browser prepareForNavigationCommand];
    WKWebView *view = self.browser.webView;
    if ([view goBack]) NavigationRequested(view);
}

- (void)goForward:(id)sender {
    if (!self.canGoForward) return;
    [self.browser prepareForNavigationCommand];
    WKWebView *view = self.browser.webView;
    if ([view goForward]) NavigationRequested(view);
}

- (void)reload:(id)sender {
    if (!self.canReload) return;
    [self.browser prepareForNavigationCommand];
    WKWebView *view = self.browser.webView;
    if ([view reload]) NavigationRequested(view);
}

- (void)stop:(id)sender {
    if (!self.canStop) return;
    WKWebView *view = self.browser.webView;
    [self.addresses objectForKey:view].request = nil;
    [view stopLoading];
}

- (WKBackForwardListItem *)documentItemForWebView:(WKWebView *)view
                                          address:(VeinAddress *)address
                                      currentItem:(WKBackForwardListItem *)item {
    if (address.decidingTraversal || !address.committed) return nil;
    NSURL *reported = view.URL;
    // A retained page can still replace its own URL while the cursor
    // points at a failed traversal. Follow the page's entry in that case.
    if (![reported isEqual:item.URL] && [reported isEqual:address.item.URL]) item = address.item;
    // replaceState may change the URL of an existing item in place.
    if (item == address.interruptedItem && [reported isEqual:address.interruptedURL]) return nil;
    return [reported isEqual:item.URL] && SameOrigin(reported, address.committed) ? item : nil;
}

- (WKBackForwardListItem *)documentItemForWebView:(WKWebView *)view {
    return [self documentItemForWebView:view
                                address:[self.addresses objectForKey:view]
                            currentItem:view.backForwardList.currentItem];
}

- (void)sync {
    WKWebView *view = self.observedView;
    VeinBrowser *browser = self.browser;
    if (!view || view != browser.webView) return;

    BOOL loading = view.loading;
    WKBackForwardListItem *currentItem = view.backForwardList.currentItem;
    NSTextField *field = browser.addressField;
    Snapshot snapshot = {
        .loading = loading,
        .has_entry = currentItem != nil,
        .editing = self.editing && field.currentEditor != nil
    };
    Controls controls = vein_navigation_controls(&snapshot);
    BOOL canGoBack = view.canGoBack;
    if (self.backEnabled != canGoBack) {
        self.backEnabled = canGoBack;
        self.back.enabled = canGoBack;
    }
    BOOL canGoForward = view.canGoForward;
    if (self.forwardEnabled != canGoForward) {
        self.forwardEnabled = canGoForward;
        self.forward.enabled = canGoForward;
    }
    BOOL canRefresh = controls.reload || controls.stop;
    if (self.refreshEnabled != canRefresh) {
        self.refreshEnabled = canRefresh;
        self.refresh.enabled = canRefresh;
    }
    if (self.showingStop != controls.stop) {
        self.showingStop = controls.stop;
        if (controls.stop) {
            SetAction(self.refresh, StopSymbol(), @"Stop", @selector(stop:));
        } else {
            SetAction(self.refresh, ReloadSymbol(), @"Reload", @selector(reload:));
        }
    }
    if (self.spinnerActive != controls.stop) {
        self.spinnerActive = controls.stop;
        self.spinner.hidden = !controls.stop;
        if (controls.stop) [self.spinner startAnimation:nil];
        else [self.spinner stopAnimation:nil];
    }

    VeinAddress *address = [self.addresses objectForKey:view];
    // Check focus after all failure observers have run. A recovery panel
    // takes precedence over selecting the address for correction.
    if (view.hidden || !controls.update_address) address.failed = NO;
    // A no-content response can leave URL or the list cursor pointing at
    // an uncommitted destination. Only follow same-document changes here.
    // A new document (including a change of origin) must commit first.
    WKBackForwardListItem *item = [self documentItemForWebView:view address:address currentItem:currentItem];
    if (item && (!loading || address.loadingDocument)) {
        // WebKit can advance both URL and currentItem before deciding
        // whether the traversal needs a new document. Remember the URL
        // we would otherwise lose while following pushState and hashes.
        if (item != address.item) {
            if (loading) address.beforeTraversal = address.committed;
            address.item = item;
        }
        if (![item.URL isEqual:address.committed]) address.failed = NO;
        address.committed = item.URL;
        // A submitted fragment can take effect while subresources are
        // loading. Follow the document again, but retain the request in
        // case this is an idle notification before its provisional start.
        address.showingRequest = NO;
    }
    if (!loading) {
        address.loadingDocument = nil;
        address.showingRequest = NO;
    }
    if (address.committed != self.visibleDocumentURL) {
        NSURL *visible = DisplayURL(address.committed);
        if (self.visibleDocumentURL != visible && ![self.visibleDocumentURL isEqual:visible]) {
            self.visibleDocumentURL = visible;
        }
    }
    // A failed submission stays selected across subsequent idle updates
    // until editing ends or another navigation starts.
    BOOL pending = address.request && address.showingRequest;
    NSURL *url = (pending || address.failed) ? DisplayURL(address.submitted) : self.visibleDocumentURL;
    if (!address.request && !address.failed) address.submitted = nil;
    if (!controls.update_address) return;
    NSString *text = url.absoluteString ?: @"";
    if (![field.stringValue isEqual:text]) {
        field.stringValue = text;
        if (field.currentEditor) [field selectText:nil];
    }
    if (address.failed && !field.currentEditor) [field selectText:nil];
}

// Let WebKit finish changing the history list and AppKit finish releasing
// the field editor. No URL, loading flag or view is captured by this block.
- (void)scheduleSync {
    if (self.syncPending) return;
    self.syncPending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.syncPending = NO;
        [self sync];
    });
}

- (void)textChanged:(NSNotification *)notification { self.editing = YES; }

- (void)editingEnded:(NSNotification *)notification {
    [self.addresses objectForKey:self.observedView].failed = NO;
    self.editing = NO;
    [self scheduleSync];
}

- (void)configureWebView:(WKWebView *)view {
    [self.addresses setObject:[VeinAddress new] forKey:view];
}

- (void)transferWebView:(WKWebView *)view toFeature:(VeinNavigation *)destination {
    VeinMoveRecord(self.addresses, destination.addresses, view);
    // didShow refreshes immediately. Also honor a queued history update
    // that needs to run after WebKit advances its cursor.
    if (self.syncPending) [destination scheduleSync];
}

- (void)webView:(WKWebView *)view willDecideNavigationAction:(WKNavigationAction *)action {
    if (action.navigationType != WKNavigationTypeBackForward) return;
    VeinAddress *address = [self.addresses objectForKey:view];
    if (!address.loadingDocument) return;
    // Same-document Back/Forward skips this hook. For a new document,
    // restore the previous address until the destination actually commits.
    if (address.beforeTraversal && address.item == view.backForwardList.currentItem &&
        [address.item.URL isEqual:action.request.URL]) {
        address.committed = address.beforeTraversal;
    }
    address.decidingTraversal = action;
    if (view == self.observedView) [self sync];
}

- (void)webView:(WKWebView *)view didCancelNavigationAction:(WKNavigationAction *)action {
    VeinAddress *address = [self.addresses objectForKey:view];
    if (address.decidingTraversal != action) return;
    // Resume same-document URL tracking even if subresources are still loading.
    address.decidingTraversal = nil;
    if (view == self.observedView) [self scheduleSync];
}

- (void)webView:(WKWebView *)view willAllowNavigationAction:(WKNavigationAction *)action {
    VeinAddress *address = [self.addresses objectForKey:view];
    address.allowedTraversalURL = action.navigationType == WKNavigationTypeBackForward ? action.request.URL : nil;
    if (address.decidingTraversal != action) return;
    address.decidingTraversal = nil;
    address.loadingDocument = nil;
    if (view == self.observedView) [self scheduleSync];
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    VeinAddress *address = [self.addresses objectForKey:view];
    address.traversalURL = address.allowedTraversalURL;
    address.traversal = address.traversalURL ? navigation : nil;
    address.allowedTraversalURL = nil;
    address.loadingDocument = nil;
    address.failed = NO;
    address.showingRequest = address.request == navigation;
    if (view == self.observedView) [self scheduleSync];
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    VeinAddress *address = [self.addresses objectForKey:view];
    VeinTrust *trust = [self.browser featureOfClass:VeinTrust.class];
    address.committed = [trust committedURLForWebView:view];
    address.loadingDocument = navigation;
    WKBackForwardListItem *item = view.backForwardList.currentItem;
    if ([item.URL isEqual:address.committed] || ![address.item.URL isEqual:address.committed]) {
        address.item = item;
    }
    address.interruptedItem = nil;
    address.interruptedURL = nil;
    address.traversal = nil;
    address.traversalURL = nil;
    address.beforeTraversal = nil;
    address.decidingTraversal = nil;
    if (address.request == navigation) address.request = nil;
    if (view == self.observedView) [self scheduleSync];
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    VeinAddress *address = [self.addresses objectForKey:view];
    if (address.loadingDocument == navigation) address.loadingDocument = nil;
    if (address.request == navigation) address.request = nil;
}

- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation
      withError:(NSError *)error {
    VeinAddress *address = [self.addresses objectForKey:view];
    WKBackForwardListItem *item = view.backForwardList.currentItem;
    // A retained document can push a new entry while a request is pending.
    // Only the traversal that targeted this entry can mark it interrupted.
    if (address.traversal == navigation && [item.URL isEqual:address.traversalURL] &&
        ![item.URL isEqual:address.committed]) {
        address.interruptedItem = item;
        address.interruptedURL = item.URL;
    }
    if (!address.request || address.request != navigation) return;
    BOOL networkError = [error.domain isEqual:NSURLErrorDomain] &&
        error.code != NSURLErrorCancelled && ![VeinTrust isCertificateError:error];
    BOOL restrictedPort = [error.domain isEqual:@"WebKitErrorDomain"] && error.code == 103;
    address.request = nil;
    address.failed = view == self.observedView && (networkError || restrictedPort);
    if (view == self.observedView) [self scheduleSync];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if (context == NavigationContext) [self scheduleSync];
    else [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (void)observeView:(WKWebView *)view {
    WKWebView *old = self.observedView;
    if (old == view) return;
    for (NSString *key in @[@"URL", @"loading", @"canGoBack", @"canGoForward"]) {
        [old removeObserver:self forKeyPath:key context:NavigationContext];
        [view addObserver:self forKeyPath:key options:0 context:NavigationContext];
    }
    self.observedView = view;
}

- (void)didShowWebView:(WKWebView *)view {
    [self observeView:view];
    [self sync];
}

- (void)willHideWebView:(WKWebView *)view {
    [self.addresses objectForKey:view].failed = NO;
    [self observeView:nil];
    if (self.visibleDocumentURL) self.visibleDocumentURL = nil;
    if (self.backEnabled) {
        self.backEnabled = NO;
        self.back.enabled = NO;
    }
    if (self.forwardEnabled) {
        self.forwardEnabled = NO;
        self.forward.enabled = NO;
    }
    if (self.refreshEnabled) {
        self.refreshEnabled = NO;
        self.refresh.enabled = NO;
    }
    if (self.spinnerActive) {
        self.spinnerActive = NO;
        [self.spinner stopAnimation:nil];
        self.spinner.hidden = YES;
    }
    [self.browser.addressField abortEditing];
    self.editing = NO;
    if (self.browser.addressField.stringValue.length) self.browser.addressField.stringValue = @"";
}

- (void)willCloseWebView:(WKWebView *)view {
    // Session can capture the closed tab after us in the same callback pass.
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.addresses removeObjectForKey:view];
    });
}

- (void)windowWillClose {
    [self observeView:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
@end
