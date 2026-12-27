#import "Trust.h"

typedef NS_ENUM(uint8_t, Disposition) {
    Block, Web, Internal, External, DownloadOnly, Embedded
};

extern uint8_t vein_navigation_policy(const char *, size_t, bool, uint8_t);

static Disposition policy(NSURL *url, BOOL subframe, BOOL start) {
    NSString *scheme = url.scheme.lowercaseString;
    if (!scheme.length) return Block;
    if ([scheme isEqual:@"about"] && ![url.absoluteString isEqual:@"about:blank"] &&
        ![url.absoluteString isEqual:@"about:srcdoc"]) return Block;
    return vein_navigation_policy(scheme.UTF8String, scheme.length, url.host.length > 0,
                                  subframe ? 1 : start ? 2 : 0);
}

// Keep the encoded host (including IDNA and IPv6 brackets). Never format
// the authority from a page title, an unparsed URL or its decoded userinfo.
static NSString *origin(NSURL *url) {
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    BOOL http = [parts.scheme.lowercaseString isEqual:@"http"];
    NSString *port = @"";
    if (parts.port && parts.port.integerValue != (http ? 80 : 443)) {
        port = [@":" stringByAppendingString:parts.port.stringValue];
    }
    return [NSString stringWithFormat:@"%@://%@%@", parts.scheme.lowercaseString, parts.encodedHost, port];
}

@interface VeinSite : NSObject
@property(nonatomic) NSURL *url;
@property(nonatomic, readonly) NSString *originText;
@property WKNavigation *navigation;
@property NSURL *responseURL;
@property NSString *warning;
@property BOOL hasDocument;
@end

@implementation VeinSite
- (void)setUrl:(NSURL *)url {
    if (_url == url || [_url isEqual:url]) return;
    _url = url;
    if (!url) {
        _originText = @"";
        return;
    }
    NSString *name = origin(url);
    if ([url.scheme.lowercaseString isEqual:@"http"]) {
        name = [name stringByAppendingString:@"  ·  Not secure"];
    }
    _originText = name;
}
@end

@implementation VeinTrust {
    __weak VeinBrowser *_browser;
    NSMapTable<WKWebView *, VeinSite *> *_sites;
    CFMutableDictionaryRef _observerCache;
    NSURL *_startPage;
    NSTextField *_identity;
    NSStackView *_warning;
    NSTextField *_message;
    NSString *_identityText;
    BOOL _identityHidden;
    NSString *_warningText;
    BOOL _warningHidden;
}
VEIN_FEATURE(VeinTrust)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _sites = [NSMapTable weakToStrongObjectsMapTable];
        _identityText = @"";
        _identityHidden = YES;
        _warningText = @"";
        _warningHidden = YES;
        _identity = [NSTextField wrappingLabelWithString:@""];
        _identity.identifier = @"VeinOrigin";
        _identity.lineBreakMode = NSLineBreakByCharWrapping;
        _identity.alignment = NSTextAlignmentCenter;
        _identity.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightMedium];
        _identity.accessibilityLabel = @"Current site";
        _identity.hidden = YES;
        [browser.topRows addArrangedSubview:_identity];

        _message = [NSTextField wrappingLabelWithString:@""];
        _message.lineBreakMode = NSLineBreakByCharWrapping;
        NSButton *back = [NSButton buttonWithTitle:@"Go Back" target:self action:@selector(returnToSafety:)];
        _warning = [NSStackView stackViewWithViews:@[_message, back]];
        _warning.edgeInsets = NSEdgeInsetsMake(6, 12, 6, 12);
        _warning.identifier = @"VeinConnectionBlocked";
        _warning.hidden = YES;
        [browser.topRows addArrangedSubview:_warning];
    }
    return self;
}

- (void)configureWebView:(WKWebView *)view {
    [_sites setObject:[VeinSite new] forKey:view];
    // Leave authentication challenges and certificate validation to WebKit.
    // Do not install a script bridge or grant file access to web content.
    view.navigationDelegate = self;
}

- (void)transferWebView:(WKWebView *)view toFeature:(VeinTrust *)destination {
    VeinMoveRecord(_sites, destination->_sites, view);
    view.navigationDelegate = destination;
}

- (void)willCloseWebView:(WKWebView *)view {
    view.navigationDelegate = nil;
    [_sites removeObjectForKey:view];
}

- (void)didCloseAllWebViews {
    if (_observerCache) CFDictionaryRemoveAllValues(_observerCache);
}

- (void)dealloc {
    if (_observerCache) CFRelease(_observerCache);
}

- (void)didShowWebView:(WKWebView *)view {
    VeinSite *site = [_sites objectForKey:view];
    NSString *name = site.originText ?: @"";
    BOOL hideIdentity = !site.url;
    if (_identityText != name && ![_identityText isEqualToString:name]) {
        _identityText = name;
        _identity.stringValue = name;
    }
    if (_identityHidden != hideIdentity) {
        _identityHidden = hideIdentity;
        _identity.hidden = hideIdentity;
    }
    NSString *warning = site.warning ?: @"";
    BOOL hideWarning = !site.warning;
    if (_warningText != warning && ![_warningText isEqualToString:warning]) {
        _warningText = warning;
        _message.stringValue = warning;
    }
    if (_warningHidden != hideWarning) {
        _warningHidden = hideWarning;
        _warning.hidden = hideWarning;
    }
}

- (void)refresh:(WKWebView *)view {
    if (view == _browser.webView) [self didShowWebView:view];
}

- (void)returnToSafety:(id)sender {
    WKWebView *view = _browser.webView;
    VeinSite *site = [_sites objectForKey:view];
    site.warning = nil;
    [self refresh:view];
    // A provisional failure leaves the preceding document in place.
    if (!site.hasDocument) [_browser loadStartPage:view];
}

- (NSURL *)committedURLForWebView:(WKWebView *)view {
    return [_sites objectForKey:view].url;
}

+ (BOOL)isWebURL:(NSURL *)url {
    return policy(url, NO, NO) == Web;
}

+ (BOOL)isCertificateError:(NSError *)error {
    return [error.domain isEqual:NSURLErrorDomain] &&
           error.code <= NSURLErrorSecureConnectionFailed &&
           error.code >= NSURLErrorClientCertificateRequired;
}

- (BOOL)isStartPage:(NSURL *)url {
    if (!url.isFileURL) return NO;
    if (_startPage) return [_startPage isEqual:url];
    if ([_browser isStartPage:url]) {
        _startPage = url;
        return YES;
    }
    return NO;
}

- (NSArray<id<VeinNavigationObserver>> *)observersFor:(SEL)selector {
    if (!selector) return @[];
    if (_observerCache) {
        NSArray *cached = (__bridge NSArray *)CFDictionaryGetValue(_observerCache, selector);
        if (cached) return cached;
    }
    NSArray<id<VeinFeature>> *features = _browser.features;
    if (!features) return @[];
    NSMutableArray *observers = [NSMutableArray array];
    for (id feature in features) {
        if (feature != self && [feature respondsToSelector:selector]) [observers addObject:feature];
    }
    NSArray *result = [observers copy];
    if (!_observerCache) {
        _observerCache = CFDictionaryCreateMutable(kCFAllocatorDefault, 16, NULL, &kCFTypeDictionaryValueCallBacks);
    }
    CFDictionarySetValue(_observerCache, selector, (__bridge const void *)result);
    return result;
}

- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action
        decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    NSURL *url = action.request.URL;
    BOOL main = action.targetFrame.isMainFrame;
    BOOL start = main && url.isFileURL &&
        (action.navigationType == WKNavigationTypeOther ||
         action.navigationType == WKNavigationTypeBackForward ||
         action.navigationType == WKNavigationTypeReload) &&
        [self isStartPage:url];
    Disposition request = policy(url, action.targetFrame && !main, start);
    if (request == Block || request == External) {
        decide(WKNavigationActionPolicyCancel);
        if (request == External) {
            for (id<VeinNavigationObserver> observer in
                 [self observersFor:@selector(requestExternalURL:fromFrame:inWebView:)]) {
                [observer requestExternalURL:url fromFrame:action.sourceFrame inWebView:view];
            }
        }
        return;
    }
    if (request == Web) {
        for (id<VeinNavigationObserver> observer in [self observersFor:@selector(webView:handleModifiedClick:)]) {
            if ([observer webView:view handleModifiedClick:action]) {
                decide(WKNavigationActionPolicyCancel);
                return;
            }
        }
    }
    BOOL generatedDownload = (request == DownloadOnly || request == Embedded) && action.shouldPerformDownload;
    if (request == Web || generatedDownload) {
        for (id<VeinNavigationObserver> observer in [self observersFor:@selector(webView:shouldDownloadAction:)]) {
            if ([observer webView:view shouldDownloadAction:action]) {
                decide(WKNavigationActionPolicyDownload);
                return;
            }
        }
    }
    if (request == DownloadOnly || generatedDownload) {
        decide(WKNavigationActionPolicyCancel);
        return;
    }
    if (!main) {
        decide(WKNavigationActionPolicyAllow);
        return;
    }
    for (id<VeinNavigationObserver> observer in [self observersFor:@selector(webView:willDecideNavigationAction:)]) {
        [observer webView:view willDecideNavigationAction:action];
    }
    void (^complete)(BOOL) = ^(BOOL allow) {
        if (!allow || ![self->_sites objectForKey:view]) {
            decide(WKNavigationActionPolicyCancel);
            for (id<VeinNavigationObserver> observer in [self observersFor:@selector(webView:didCancelNavigationAction:)]) {
                [observer webView:view didCancelNavigationAction:action];
            }
            return;
        }
        for (id<VeinNavigationObserver> observer in [self observersFor:@selector(webView:willAllowNavigationAction:)]) {
            [observer webView:view willAllowNavigationAction:action];
        }
        decide(WKNavigationActionPolicyAllow);
    };
    id<VeinNavigationObserver> owner = [self observersFor:@selector(webView:confirmNavigation:completion:)].firstObject;
    if (owner) [owner webView:view confirmNavigation:action completion:complete];
    else complete(YES);
}

- (void)webView:(WKWebView *)view decidePolicyForNavigationResponse:(WKNavigationResponse *)response
        decisionHandler:(void (^)(WKNavigationResponsePolicy))decide {
    // WebKit can commit an empty document for a typed 204. A No Content
    // response must leave the current document and its origin in place.
    if (response.isForMainFrame && [response.response isKindOfClass:NSHTTPURLResponse.class] &&
        ((NSHTTPURLResponse *)response.response).statusCode == 204) {
        decide(WKNavigationResponsePolicyCancel);
        return;
    }
    NSURL *url = response.response.URL;
    BOOL main = response.isForMainFrame;
    Disposition result = policy(url, !main, main && [self isStartPage:url]);
    if (result == Web || result == DownloadOnly || result == Embedded) {
        for (id<VeinNavigationObserver> observer in [self observersFor:@selector(webView:shouldDownloadResponse:)]) {
            if ([observer webView:view shouldDownloadResponse:response]) {
                decide(WKNavigationResponsePolicyDownload);
                return;
            }
        }
    }
    BOOL allow = result == Web || result == Internal || result == Embedded;
    if (allow && response.isForMainFrame) {
        [_sites objectForKey:view].responseURL = url;
    }
    decide(allow ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyCancel);
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    VeinSite *site = [_sites objectForKey:view];
    site.navigation = navigation;
    site.responseURL = nil;
    site.warning = nil;
    [self refresh:view];
    for (id<VeinNavigationObserver> observer in [self observersFor:_cmd]) {
        [observer webView:view didStartProvisionalNavigation:navigation];
    }
}

- (void)webView:(WKWebView *)view didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)navigation {
    for (id<VeinNavigationObserver> observer in [self observersFor:_cmd]) {
        [observer webView:view didReceiveServerRedirectForProvisionalNavigation:navigation];
    }
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    VeinSite *site = [_sites objectForKey:view];
    // A second request may already own view.URL. Use the history item
    // unless the committing navigation's main response confirms the URL.
    // Reload after an interrupted traversal can leave the cursor behind.
    NSURL *committed = view.backForwardList.currentItem.URL;
    NSURL *reported = view.URL;
    if (site.navigation == navigation && site.responseURL && reported && ![committed isEqual:reported]) {
        // The HTTP response may omit the document's fragment.
        NSURLComponents *document = [NSURLComponents componentsWithURL:reported resolvingAgainstBaseURL:NO];
        document.fragment = nil;
        if ([site.responseURL isEqual:reported] || [site.responseURL isEqual:document.URL]) {
            committed = reported;
        }
    }
    NSURLComponents *parts = committed ? [NSURLComponents componentsWithURL:committed resolvingAgainstBaseURL:NO] : nil;
    parts.user = nil;
    parts.password = nil;
    site.url = [VeinTrust isWebURL:parts.URL] ? parts.URL : nil;
    site.hasDocument = YES;
    site.warning = nil;
    [self refresh:view];
    for (id<VeinNavigationObserver> observer in [self observersFor:_cmd]) {
        [observer webView:view didCommitNavigation:navigation];
    }
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    for (id<VeinNavigationObserver> observer in [self observersFor:_cmd]) {
        [observer webView:view didFinishNavigation:navigation];
    }
}

- (void)handleFailure:(NSError *)error inView:(WKWebView *)view navigation:(WKNavigation *)navigation
          provisional:(BOOL)provisional {
    VeinSite *site = [_sites objectForKey:view];
    if (site.navigation != navigation || ![VeinTrust isCertificateError:error]) return;

    NSURL *failed = error.userInfo[NSURLErrorFailingURLErrorKey];
    NSString *target = [VeinTrust isWebURL:failed] ? origin(failed) : @"this site";
    BOOL serverCertificate = error.code <= NSURLErrorServerCertificateHasBadDate &&
                             error.code >= NSURLErrorServerCertificateNotYetValid;
    site.warning = serverCertificate
        ? [NSString stringWithFormat:@"Connection blocked. Vein couldn’t verify the certificate for %@.", target]
        : [NSString stringWithFormat:@"Connection blocked. Vein couldn’t establish a secure connection to %@.", target];
    if (!provisional) site.hasDocument = NO;
    [self refresh:view];
}

- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self handleFailure:error inView:view navigation:navigation provisional:YES];
    for (id<VeinNavigationObserver> observer in [self observersFor:_cmd]) {
        [observer webView:view didFailProvisionalNavigation:navigation withError:error];
    }
}

- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self handleFailure:error inView:view navigation:navigation provisional:NO];
    for (id<VeinNavigationObserver> observer in [self observersFor:_cmd]) {
        [observer webView:view didFailNavigation:navigation withError:error];
    }
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [_sites setObject:[VeinSite new] forKey:view];
    [self refresh:view];
    for (id<VeinNavigationObserver> observer in [self observersFor:_cmd]) {
        [observer webViewWebContentProcessDidTerminate:view];
    }
}

- (void)webView:(WKWebView *)view navigationAction:(WKNavigationAction *)action didBecomeDownload:(WKDownload *)download {
    for (id<VeinNavigationObserver> observer in [self observersFor:_cmd]) {
        [observer webView:view navigationAction:action didBecomeDownload:download];
    }
}

- (void)webView:(WKWebView *)view navigationResponse:(WKNavigationResponse *)response didBecomeDownload:(WKDownload *)download {
    for (id<VeinNavigationObserver> observer in [self observersFor:_cmd]) {
        [observer webView:view navigationResponse:response didBecomeDownload:download];
    }
}
@end
