#import "Navigation.h"
#import "Trust.h"

extern const char *vein_failure_text(int64_t urlError, bool renderer, bool detail);
extern bool vein_retry_with_reload(bool renderer, bool provisional);

// One record per pending or failed top-level load. Never insert a local
// document into WebKit's history or give page scripts access to these controls.
@interface VeinLoad : NSObject
@property(nonatomic) WKNavigation *navigation;
@property(nonatomic) NSURL *destination;
@property(nonatomic) NSString *title;
@property(nonatomic) NSString *advice;
@property(nonatomic) BOOL reload;
@end
@implementation VeinLoad
@end

@interface VeinErrors : NSObject <VeinNavigationObserver>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, VeinLoad *> *loads;
@property(nonatomic) NSView *panel;
@end

@implementation VeinErrors
VEIN_FEATURE(VeinErrors)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _loads = [NSMapTable weakToStrongObjectsMapTable];
    }
    return self;
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    [self clear:view];
    VeinLoad *load = [VeinLoad new];
    load.navigation = navigation;
    load.destination = view.URL;
    [self.loads setObject:load forKey:view];
}

- (void)webView:(WKWebView *)view didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)navigation {
    VeinLoad *load = [self.loads objectForKey:view];
    if (load.navigation == navigation) load.destination = view.URL ?: load.destination;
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
    // Downloads and policy decisions can interrupt with the legacy WebKit code.
    if ([VeinTrust isCertificateError:error] ||
        ([error.domain isEqualToString:@"WebKitErrorDomain"] && error.code == 102)) {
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
    VeinTrust *trust = [self.browser featureOfClass:VeinTrust.class];
    NSURL *url = view.URL ?: [trust committedURLForWebView:view] ?: view.backForwardList.currentItem.URL;
    [self showFailure:view destination:url code:0 renderer:YES provisional:NO];
}

- (void)showFailure:(WKWebView *)view destination:(NSURL *)url code:(NSInteger)code
           renderer:(BOOL)renderer provisional:(BOOL)provisional {
    [self clear:view];
    const char *title = vein_failure_text(code, renderer, false);
    if (!*title) return;
    VeinLoad *load = [VeinLoad new];
    if ([VeinTrust isWebURL:url]) {
        NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
        parts.user = nil;
        parts.password = nil;
        load.destination = parts.URL;
    }
    load.title = @(title);
    load.advice = @(vein_failure_text(code, renderer, true));
    load.reload = vein_retry_with_reload(renderer, provisional);
    [self.loads setObject:load forKey:view];
    if (view == self.browser.webView) [self didShowWebView:view];
}

- (void)retry:(NSButton *)sender {
    WKWebView *view = self.browser.webView;
    VeinLoad *load = [self.loads objectForKey:view];
    if (!load.title) return;
    if (load.reload && [view reload]) return;
    if (load.destination) {
        VeinNavigation *navigation = [self.browser featureOfClass:VeinNavigation.class];
        [navigation openURL:load.destination];
    } else {
        [self.browser loadStartPage:view];
    }
}

- (void)back:(NSButton *)sender {
    [self clear:self.browser.webView];
}

- (void)clear:(WKWebView *)view {
    if (view == self.browser.webView) [self willHideWebView:view];
    [self.loads removeObjectForKey:view];
}

- (void)willCloseWebView:(WKWebView *)view {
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
    NSStackView *actions = [NSStackView stackViewWithViews:@[retry]];
    if (!load.reload && view.backForwardList.currentItem) {
        [actions insertArrangedSubview:[NSButton buttonWithTitle:@"Back" target:self action:@selector(back:)] atIndex:0];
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
    view.hidden = YES;
    [view.superview addSubview:panel];
    [NSLayoutConstraint activateConstraints:@[
        [panel.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],
        [panel.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
        [panel.widthAnchor constraintLessThanOrEqualToAnchor:view.widthAnchor constant:-40],
        [panel.widthAnchor constraintLessThanOrEqualToConstant:520],
    ]];
    if (!self.browser.addressField.currentEditor) [view.window makeFirstResponder:retry];
    NSAccessibilityPostNotificationWithUserInfo(view.window, NSAccessibilityAnnouncementRequestedNotification, @{
        NSAccessibilityAnnouncementKey: load.title,
        NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh),
    });
}
@end
