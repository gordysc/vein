#import "Navigation.h"
#import "Trust.h"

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

static NSURL *ParseAddress(NSString *input, AddressKind kind) {
    if (kind == BareHost) input = [@"https://" stringByAppendingString:input];
    else if (kind != ExplicitURL) return nil;
    NSURL *url = [NSURL URLWithString:input];
    if (![VeinTrust isWebURL:url] || url.user || url.password || url.port.integerValue > 65535) {
        return nil;
    }
    return url;
}

static void SetAction(NSButton *button, NSString *symbol, NSString *label, SEL action) {
    button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
    button.accessibilityLabel = label;
    button.toolTip = label;
    button.action = action;
}

static void *NavigationContext = &NavigationContext;

@interface VeinNavigation () <VeinNavigationObserver>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic, weak) WKWebView *observedView;
@property(nonatomic) NSButton *back;
@property(nonatomic) NSButton *forward;
@property(nonatomic) NSButton *refresh;
@property(nonatomic) NSProgressIndicator *spinner;
@property(nonatomic) BOOL syncPending;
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
        _back = [self button];
        _forward = [self button];
        _refresh = [self button];
        SetAction(_back, @"chevron.backward", @"Back", @selector(goBack:));
        SetAction(_forward, @"chevron.forward", @"Forward", @selector(goForward:));
        _spinner = [NSProgressIndicator new];
        _spinner.style = NSProgressIndicatorStyleSpinning;
        _spinner.controlSize = NSControlSizeSmall;
        _spinner.displayedWhenStopped = NO;
        _spinner.accessibilityLabel = @"Loading";
        [browser.leadingControls addArrangedSubview:_spinner];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(editingEnded:)
            name:NSControlTextDidEndEditingNotification object:browser.addressField];
    }
    return self;
}

+ (NSURL *)URLForAddress:(NSString *)address {
    NSString *input = [address stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return ParseAddress(input, Classify(input));
}

- (BOOL)submitAddress:(NSString *)address {
    NSString *input = [address stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    AddressKind kind = Classify(input);
    if (kind == SearchTerms) {
        for (id feature in self.browser.features) {
            if ([feature conformsToProtocol:@protocol(VeinSearchProvider)]) {
                NSURL *url = [feature searchURLForTerms:input];
                return url && [self openURL:url];
            }
        }
        return NO;
    }
    NSURL *url = ParseAddress(input, kind);
    return url && [self openURL:url];
}

- (BOOL)openURL:(NSURL *)url {
    if (![VeinTrust isWebURL:url]) return NO;
    return [self.browser.webView loadRequest:[NSURLRequest requestWithURL:url]] != nil;
}

- (BOOL)canGoBack { return self.browser.webView.canGoBack; }
- (BOOL)canGoForward { return self.browser.webView.canGoForward; }

- (Controls)controls {
    WKWebView *view = self.browser.webView;
    Snapshot snapshot = {
        .loading = view.loading,
        .has_entry = view.backForwardList.currentItem != nil,
        .editing = self.browser.addressField.currentEditor != nil
    };
    return vein_navigation_controls(&snapshot);
}

- (BOOL)canReload { return self.controls.reload; }
- (BOOL)canStop { return self.controls.stop; }

- (void)goBack:(id)sender { if (self.canGoBack) [self.browser.webView goBack]; }
- (void)goForward:(id)sender { if (self.canGoForward) [self.browser.webView goForward]; }
- (void)reload:(id)sender { if (self.canReload) [self.browser.webView reload]; }
- (void)stop:(id)sender { if (self.canStop) [self.browser.webView stopLoading]; }

- (void)sync {
    WKWebView *view = self.observedView;
    if (!view || view != self.browser.webView) return;

    Controls controls = self.controls;
    self.back.enabled = self.canGoBack;
    self.forward.enabled = self.canGoForward;
    self.refresh.enabled = controls.reload || controls.stop;
    if (controls.stop) {
        SetAction(self.refresh, @"xmark", @"Stop", @selector(stop:));
        [self.spinner startAnimation:nil];
    } else {
        SetAction(self.refresh, @"arrow.clockwise", @"Reload", @selector(reload:));
        [self.spinner stopAnimation:nil];
    }

    if (!controls.update_address) return;
    // The history item follows pushState/replaceState, unlike didCommit.
    // WKWebView.URL by itself can be a provisional request.
    NSURL *url = view.backForwardList.currentItem.URL;
    if (![VeinTrust isWebURL:url]) url = nil;
    if (url.user || url.password) {
        NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
        parts.user = nil;
        parts.password = nil;
        url = parts.URL;
    }
    self.browser.addressField.stringValue = url.absoluteString ?: @"";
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

- (void)editingEnded:(NSNotification *)notification { [self scheduleSync]; }

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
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

- (void)windowWillClose {
    [self observeView:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
@end
