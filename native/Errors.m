#import "Navigation.h"
#import "Trust.h"

extern const char *vein_failure_text(int64_t urlError, bool renderer, bool detail);
typedef NS_ENUM(uint8_t, RetryAction) { BackOnly, ReloadPage, RevisitItem, OpenDestination };
extern RetryAction vein_retry_action(bool get, bool provisional, bool history);
static void *FailureURLContext = &FailureURLContext;

// One record per pending or failed top-level load. Never insert a local
// document into WebKit's history or give page scripts access to these controls.
@interface VeinLoad : NSObject
@property(nonatomic) WKNavigation *navigation;
@property(nonatomic) NSURL *destination;
@property(nonatomic) NSString *title;
@property(nonatomic) NSString *advice;
@property(nonatomic) BOOL nonGET;
@property(nonatomic) BOOL history;
@property(nonatomic) WKBackForwardListItem *previous;
@property(nonatomic) WKBackForwardListItem *selected;
@property(nonatomic) NSURL *selectedURL;
@property(nonatomic) RetryAction retry;
@end
@implementation VeinLoad
@end

@interface VeinErrors : NSObject <VeinNavigationObserver>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, VeinLoad *> *loads;
@property(nonatomic) NSMapTable<WKWebView *, VeinLoad *> *pending;
@property(nonatomic) NSMapTable<WKWebView *, WKBackForwardListItem *> *documents;
@property(nonatomic) NSView *panel;
@end

@implementation VeinErrors
VEIN_FEATURE(VeinErrors)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _loads = [NSMapTable weakToStrongObjectsMapTable];
        _pending = [NSMapTable weakToStrongObjectsMapTable];
        _documents = [NSMapTable weakToStrongObjectsMapTable];
    }
    return self;
}

- (void)configureWebView:(WKWebView *)view {
    [view addObserver:self forKeyPath:@"URL" options:0 context:FailureURLContext];
    [view addObserver:self forKeyPath:@"loading" options:0 context:FailureURLContext];
}

- (void)webView:(WKWebView *)view willAllowNavigationAction:(WKNavigationAction *)action {
    VeinLoad *next = [VeinLoad new];
    next.nonGET = ![action.request.HTTPMethod isEqual:@"GET"];
    next.history = action.navigationType == WKNavigationTypeBackForward;
    // Back/Forward can move the list cursor before even asking for policy.
    next.previous = next.history ? [self.documents objectForKey:view] : view.backForwardList.currentItem;
    next.destination = action.request.URL;
    [self.pending setObject:next forKey:view];
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    [self clear:view];
    VeinLoad *load = [self.pending objectForKey:view] ?: [VeinLoad new];
    [self.pending removeObjectForKey:view];
    load.navigation = navigation;
    load.destination = load.destination ?: view.URL;
    [self.loads setObject:load forKey:view];
}

- (void)webView:(WKWebView *)view didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)navigation {
    VeinLoad *load = [self.loads objectForKey:view];
    if (load.navigation == navigation) load.destination = view.URL ?: load.destination;
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    if (view.backForwardList.currentItem) [self.documents setObject:view.backForwardList.currentItem forKey:view];
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    VeinLoad *load = [self.loads objectForKey:view];
    if (!load.title && load.navigation == navigation) [self clear:view];
}

- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation
      withError:(NSError *)error {
    [self failed:view navigation:navigation error:error provisional:YES];
}

- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation
      withError:(NSError *)error {
    [self failed:view navigation:navigation error:error provisional:NO];
}

- (void)failed:(WKWebView *)view navigation:(WKNavigation *)navigation
         error:(NSError *)error provisional:(BOOL)provisional {
    VeinLoad *load = [self.loads objectForKey:view];
    if (!load || load.title || load.navigation != navigation) return;
    // WebKit also reports policy changes (102) and handing off a successful
    // load to its built-in media player (204) through these callbacks.
    if ([VeinTrust isCertificateError:error] ||
        ([error.domain isEqualToString:@"WebKitErrorDomain"] && (error.code == 102 || error.code == 204))) {
        [self clear:view];
        return;
    }
    if ([error.domain isEqualToString:WKErrorDomain] && error.code == WKErrorWebContentProcessTerminated) {
        [self webViewWebContentProcessDidTerminate:view];
        return;
    }
    NSInteger code = [error.domain isEqualToString:NSURLErrorDomain] ? error.code : 0;
    NSURL *url = error.userInfo[NSURLErrorFailingURLErrorKey] ?: load.destination ?: view.URL;
    [self showFailure:view destination:url code:code renderer:NO provisional:provisional];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    NSURL *url = view.backForwardList.currentItem.URL ?: view.URL;
    [self showFailure:view destination:url code:0 renderer:YES provisional:NO];
}

- (void)showFailure:(WKWebView *)view destination:(NSURL *)url code:(NSInteger)code
           renderer:(BOOL)renderer provisional:(BOOL)provisional {
    VeinLoad *load = renderer ? [VeinLoad new] : [self.loads objectForKey:view];
    [self clear:view];
    const char *title = vein_failure_text(code, renderer, false);
    if (!*title) return;
    load.navigation = nil;
    load.destination = nil;
    if ([VeinTrust isWebURL:url]) {
        NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
        parts.user = nil;
        parts.password = nil;
        load.destination = parts.URL;
    }
    load.title = @(title);
    load.advice = @(vein_failure_text(code, renderer, true));
    load.selected = view.backForwardList.currentItem;
    load.selectedURL = load.selected.URL;
    load.retry = vein_retry_action(!load.nonGET, provisional, load.history && load.selected != load.previous);
    [self.loads setObject:load forKey:view];
    if (view == self.browser.webView) [self didShowWebView:view];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if (context != FailureURLContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    // Fragment and History API transitions can skip didStartProvisional.
    // Wait for history to settle and ignore WebKit rolling back a failed URL.
    WKWebView *view = object;
    VeinLoad *load = [self.loads objectForKey:view];
    dispatch_async(dispatch_get_main_queue(), ^{
        WKBackForwardListItem *item = view.backForwardList.currentItem;
        if ([self.loads objectForKey:view] != load || view.loading || ![item.URL isEqual:view.URL]) return;
        if (load.title && item == load.selected && [item.URL isEqual:load.selectedURL]) return;
        if (load.title) [self clear:view];
        [self.documents setObject:item forKey:view];
    });
}

- (void)retry:(NSButton *)sender {
    WKWebView *view = self.browser.webView;
    VeinLoad *load = [self.loads objectForKey:view];
    if (!load.title || load.retry == BackOnly) return;
    if (load.retry == RevisitItem) {
        [view goToBackForwardListItem:load.selected];
        return;
    }
    if (load.retry == ReloadPage && [view reload]) return;
    if (load.destination) {
        VeinNavigation *navigation = [self.browser featureOfClass:VeinNavigation.class];
        [navigation openURL:load.destination];
    } else {
        [self.browser loadStartPage:view];
    }
}

- (void)back:(NSButton *)sender {
    WKWebView *view = self.browser.webView;
    VeinLoad *load = [self.loads objectForKey:view];
    if (load.previous && load.previous != view.backForwardList.currentItem) {
        [view goToBackForwardListItem:load.previous];
    } else if (load.retry == BackOnly && !load.previous) {
        [self.browser loadStartPage:view];
    } else {
        [self clear:view];
    }
}

- (void)clear:(WKWebView *)view {
    if ([self.loads objectForKey:view].title) {
        if (view == self.browser.webView) {
            BOOL editing = self.browser.addressField.currentEditor != nil;
            [self willHideWebView:view];
            if (!editing) [view.window makeFirstResponder:view];
        }
    }
    [self.loads removeObjectForKey:view];
}

- (void)willCloseWebView:(WKWebView *)view {
    [view removeObserver:self forKeyPath:@"URL" context:FailureURLContext];
    [view removeObserver:self forKeyPath:@"loading" context:FailureURLContext];
    [self.documents removeObjectForKey:view];
    [self.pending removeObjectForKey:view];
    [self clear:view];
}

- (void)willHideWebView:(WKWebView *)view {
    if (!self.panel) return;
    [self.panel removeFromSuperview];
    self.panel = nil;
    view.hidden = NO;
}

- (void)didShowWebView:(WKWebView *)view {
    VeinLoad *load = [self.loads objectForKey:view];
    if (!load.title || self.panel) return;

    NSTextField *heading = [NSTextField labelWithString:load.title];
    heading.font = [NSFont preferredFontForTextStyle:NSFontTextStyleTitle1 options:@{}];
    NSTextField *advice = [NSTextField wrappingLabelWithString:load.advice];
    advice.alignment = NSTextAlignmentCenter;
    NSTextField *address = [NSTextField labelWithString:load.destination.absoluteString ?: @"Vein start page"];
    address.lineBreakMode = NSLineBreakByTruncatingMiddle;
    address.textColor = NSColor.secondaryLabelColor;
    address.selectable = YES;
    address.identifier = @"VeinFailureDestination";

    NSButton *retry = [NSButton buttonWithTitle:@"Retry" target:self action:@selector(retry:)];
    NSButton *back = [NSButton buttonWithTitle:@"Back" target:self action:@selector(back:)];
    NSStackView *actions = [NSStackView stackViewWithViews:load.retry == BackOnly ? @[back] : @[retry]];
    if (load.retry != BackOnly && load.retry != ReloadPage && load.selected) {
        [actions insertArrangedSubview:back atIndex:0];
    }
    NSStackView *panel = [NSStackView stackViewWithViews:@[heading, address, advice, actions]];
    panel.orientation = NSUserInterfaceLayoutOrientationVertical;
    panel.alignment = NSLayoutAttributeCenterX;
    panel.spacing = 12;
    panel.identifier = @"VeinFailure";
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.accessibilityRole = NSAccessibilityGroupRole;
    panel.accessibilityLabel = @"Vein page error";
    self.panel = panel;
    BOOL editing = self.browser.addressField.currentEditor != nil;
    view.hidden = YES;
    [view.superview addSubview:panel];
    [NSLayoutConstraint activateConstraints:@[
        [panel.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],
        [panel.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
        [panel.widthAnchor constraintLessThanOrEqualToAnchor:view.widthAnchor constant:-40],
        [panel.widthAnchor constraintLessThanOrEqualToConstant:520],
    ]];
    if (!editing) [view.window makeFirstResponder:load.retry == BackOnly ? back : retry];
    NSAccessibilityPostNotificationWithUserInfo(view.window, NSAccessibilityAnnouncementRequestedNotification, @{
        NSAccessibilityAnnouncementKey: load.title,
        NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh),
    });
}
@end
