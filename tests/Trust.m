#import "TestApp.h"
#import "Profile.h"
#import "Trust.h"
#import <Security/Security.h>
#import <objc/runtime.h>

@interface VeinTrust (TestInternals)
- (NSArray *)observersFor:(SEL)selector;
- (void)refresh:(WKWebView *)view;
@end

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Trust check failed at line %d: %s\n", __LINE__, #condition); exit(1); \
} } while (0)

// Exercise the actual delegate decisions, even for schemes WebKit would
// independently refuse. WKNavigationAction/Response have no public initializer.
@interface TestNavigation : NSObject
@property NSURLRequest *request;
@property BOOL isMainFrame;
@property BOOL shouldPerformDownload;
@end

@implementation TestNavigation
- (id)targetFrame { return self; }
- (id)sourceFrame { return nil; }
- (BOOL)isForMainFrame { return self.isMainFrame; }
- (WKNavigationType)navigationType { return WKNavigationTypeOther; }
- (NSURLResponse *)response {
    return [[NSURLResponse alloc] initWithURL:self.request.URL MIMEType:@"text/plain"
                       expectedContentLength:0 textEncodingName:nil];
}
@end

@interface TrustObserver : NSObject <VeinNavigationObserver>
@property NSURL *external;
@property BOOL acceptsDownloads;
@end

@implementation TrustObserver
VEIN_FEATURE(TrustObserver)
- (instancetype)initWithBrowser:(VeinBrowser *)browser { return [super init]; }
- (void)requestExternalURL:(NSURL *)url fromFrame:(WKFrameInfo *)frame inWebView:(WKWebView *)view {
    self.external = url;
}
- (BOOL)webView:(WKWebView *)view shouldDownloadAction:(WKNavigationAction *)action {
    return self.acceptsDownloads && [action isKindOfClass:TestNavigation.class];
}
- (BOOL)webView:(WKWebView *)view shouldDownloadResponse:(WKNavigationResponse *)response {
    return self.acceptsDownloads && [response isKindOfClass:TestNavigation.class];
}
@end

static void checkPolicy(VeinBrowser *browser, NSURL *file) {
    TrustObserver *observer = [browser featureOfClass:TrustObserver.class];
    VeinTrust *trust = [browser featureOfClass:VeinTrust.class];
    TestNavigation *test = [TestNavigation new];
    void (^expect)(NSURL *, BOOL) = ^(NSURL *url, BOOL download) {
        test.request = [NSURLRequest requestWithURL:url];
        __block int decisions = 0;
        [trust webView:browser.webView decidePolicyForNavigationAction:(id)test
            decisionHandler:^(WKNavigationActionPolicy value) {
                CHECK(value == (download ? WKNavigationActionPolicyDownload : WKNavigationActionPolicyCancel));
                decisions++;
            }];
        [trust webView:browser.webView decidePolicyForNavigationResponse:(id)test
            decisionHandler:^(WKNavigationResponsePolicy value) {
                CHECK(value == (download ? WKNavigationResponsePolicyDownload : WKNavigationResponsePolicyCancel));
                decisions++;
            }];
        CHECK(decisions == 2);
    };
    expect(file, NO); // iframe
    test.isMainFrame = YES;
    expect(file, NO);
    expect([NSURL URLWithString:@"vein://settings"], NO);
    CHECK(!observer.external);
    NSURL *external = [NSURL URLWithString:@"vein-test-external:example"];
    expect(external, NO);
    CHECK([observer.external isEqual:external]);

    for (NSString *address in @[@"data:text/plain,example", @"blob:http://127.0.0.1/example"]) {
        NSURL *url = [NSURL URLWithString:address];
        test.shouldPerformDownload = NO;
        observer.acceptsDownloads = NO;
        expect(url, NO);
        test.shouldPerformDownload = YES;
        expect(url, NO);
        observer.acceptsDownloads = YES;
        expect(url, YES);
    }
    observer.acceptsDownloads = NO;

    // Verify observer lookup caching, start-page short-circuiting, and refresh idempotence.
    NSArray *commitObs1 = [trust observersFor:@selector(webView:didCommitNavigation:)];
    NSArray *commitObs2 = [trust observersFor:@selector(webView:didCommitNavigation:)];
    CHECK(commitObs1.count > 0 && commitObs1 == commitObs2);
    NSArray *emptyObs1 = [trust observersFor:@selector(nonexistentNavigationObserverSelector:)];
    NSArray *emptyObs2 = [trust observersFor:@selector(nonexistentNavigationObserverSelector:)];
    CHECK(emptyObs1.count == 0 && emptyObs1 == emptyObs2);

    // Non-file URLs and subframe file URLs must never invoke -[VeinBrowser isStartPage:].
    __block NSUInteger startPageCalls = 0;
    Method startM = class_getInstanceMethod(VeinBrowser.class, @selector(isStartPage:));
    BOOL (*origStart)(id, SEL, NSURL *) = (void *)method_getImplementation(startM);
    IMP repStart = imp_implementationWithBlock(^BOOL(id self_, NSURL *u) {
        if (self_ == browser) startPageCalls++;
        return origStart(self_, @selector(isStartPage:), u);
    });
    method_setImplementation(startM, repStart);

    test.shouldPerformDownload = NO;
    test.isMainFrame = NO;
    test.request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://cdn.example.com/sub.html"]];
    [trust webView:browser.webView decidePolicyForNavigationAction:(id)test
        decisionHandler:^(WKNavigationActionPolicy p) { CHECK(p == WKNavigationActionPolicyAllow); }];
    [trust webView:browser.webView decidePolicyForNavigationResponse:(id)test
        decisionHandler:^(WKNavigationResponsePolicy p) { CHECK(p == WKNavigationResponsePolicyAllow); }];
    test.request = [NSURLRequest requestWithURL:file];
    [trust webView:browser.webView decidePolicyForNavigationAction:(id)test
        decisionHandler:^(WKNavigationActionPolicy p) { CHECK(p == WKNavigationActionPolicyCancel); }];
    [trust webView:browser.webView decidePolicyForNavigationResponse:(id)test
        decisionHandler:^(WKNavigationResponsePolicy p) { CHECK(p == WKNavigationResponsePolicyCancel); }];

    test.isMainFrame = YES;
    test.request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://example.com/page"]];
    [trust webView:browser.webView decidePolicyForNavigationAction:(id)test
        decisionHandler:^(WKNavigationActionPolicy p) { CHECK(p == WKNavigationActionPolicyAllow); }];
    [trust webView:browser.webView decidePolicyForNavigationResponse:(id)test
        decisionHandler:^(WKNavigationResponsePolicy p) { CHECK(p == WKNavigationResponsePolicyAllow); }];
    CHECK(startPageCalls == 0);

    // Even main-frame start-page checks should hit the cached URL once observed.
    test.request = [NSURLRequest requestWithURL:browser.webView.URL];
    [trust webView:browser.webView decidePolicyForNavigationResponse:(id)test
        decisionHandler:^(WKNavigationResponsePolicy p) { CHECK(p == WKNavigationResponsePolicyAllow); }];
    CHECK(startPageCalls == 0);

    method_setImplementation(startM, (IMP)origStart);
    imp_removeBlock(repStart);

    // Repeated refresh: on an unchanged view must not rewrite _identity.stringValue.
    NSTextField *identity = nil;
    for (NSView *row in browser.topRows.arrangedSubviews) {
        if ([row.identifier isEqual:@"VeinOrigin"]) identity = (NSTextField *)row;
    }
    CHECK(identity);
    __block NSUInteger setStringCalls = 0;
    Method setStrM = class_getInstanceMethod(NSControl.class, @selector(setStringValue:));
    void (*origSetStr)(id, SEL, NSString *) = (void *)method_getImplementation(setStrM);
    IMP repSetStr = imp_implementationWithBlock(^(id self_, NSString *val) {
        if (self_ == identity) setStringCalls++;
        origSetStr(self_, @selector(setStringValue:), val);
    });
    method_setImplementation(setStrM, repSetStr);
    for (int i = 0; i < 20; i++) [trust refresh:browser.webView];
    CHECK(setStringCalls == 0);
    method_setImplementation(setStrM, (IMP)origSetStr);
    imp_removeBlock(repSetStr);
}

// Loaded only by the test harness, only after the production delegate has
// rejected the same server. No keychain writes or process-wide trust changes.
@interface TestIssuer : NSObject <WKNavigationDelegate>
@property VeinTrust *delegate;
@property BOOL verified;
@property NSURL *pending;
@property BOOL raced;
@property WKNavigation *commit;
@end

@implementation TestIssuer
- (BOOL)respondsToSelector:(SEL)selector {
    return [super respondsToSelector:selector] || [self.delegate respondsToSelector:selector];
}

- (id)forwardingTargetForSelector:(SEL)selector {
    return self.delegate;
}

// Hold delivery of the commit until a second request is pending. Cancel
// that request before its response can replace the committed document.
- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    self.commit = navigation;
    [view loadRequest:[NSURLRequest requestWithURL:self.pending]];
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    if (self.commit) {
        NSURL *committed = view.backForwardList.currentItem.URL;
        CHECK([view.URL isEqual:self.pending]);
        [self.delegate webView:view didCommitNavigation:self.commit];
        CHECK([[self.delegate committedURLForWebView:view] isEqual:committed]);
        // Recovery must also retain the page that committed, even though
        // view.URL already points at the request we are about to stop.
        NSDictionary *snapshot = [VeinProfile objectForKey:@"session.snapshot" error:NULL];
        CHECK([[snapshot[@"windows"] firstObject][@"tabs"] isEqual:@[committed.absoluteString]]);
        self.raced = YES;
        [view stopLoading];
    }
    [self.delegate webView:view didStartProvisionalNavigation:navigation];
}

- (void)webView:(WKWebView *)view didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
        completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))complete {
    NSURLProtectionSpace *space = challenge.protectionSpace;
    CHECK([space.authenticationMethod isEqual:NSURLAuthenticationMethodServerTrust]);
    CHECK([space.host isEqual:@"127.0.0.1"]);
    NSData *der = [NSData dataWithContentsOfFile:NSProcessInfo.processInfo.environment[@"VEIN_TRUST_ANCHOR"]];
    id anchor = CFBridgingRelease(SecCertificateCreateWithData(NULL, (__bridge CFDataRef)der));
    SecTrustRef trust = space.serverTrust;
    CHECK(anchor && trust);
    CHECK(SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess);
    CHECK(SecTrustSetAnchorCertificates(trust, (__bridge CFArrayRef)@[anchor]) == errSecSuccess);
    CHECK(SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess);
    CHECK(SecTrustEvaluateWithError(trust, NULL));
    self.verified = YES;
    complete(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:trust]);
}
@end

static NSView *Row(VeinBrowser *browser, NSString *name) {
    for (NSView *row in browser.topRows.arrangedSubviews) {
        if ([row.identifier isEqual:name]) return row;
    }
    return nil;
}

void VeinTest(VeinBrowser *browser) {
    VeinTrust *trust = [browser featureOfClass:VeinTrust.class];
    WKWebView *view = browser.webView;
    CHECK(trust && view.navigationDelegate == trust);
    TestIssuer *issuer = [TestIssuer new];
    issuer.delegate = trust;
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSURL *http = [NSURL URLWithString:env[@"VEIN_TRUST_HTTP"]];
    NSURL *https = [NSURL URLWithString:env[@"VEIN_TRUST_HTTPS"]];
    NSURL *final = [NSURL URLWithString:env[@"VEIN_TRUST_FINAL"]];
    CHECK([http.host isEqual:@"127.0.0.1"] && [https.host isEqual:@"127.0.0.1"]);
    CHECK(![http.port isEqual:final.port]);
    issuer.pending = http;
    NSString *secureOrigin = [NSString stringWithFormat:@"https://127.0.0.1:%@", https.port];
    __block NSInteger step = 0;
    __block BOOL checked = NO;
    [NSTimer scheduledTimerWithTimeInterval:0.025 repeats:YES block:^(NSTimer *timer) {
        NSTextField *identity = (id)Row(browser, @"VeinOrigin");
        NSStackView *warning = (id)Row(browser, @"VeinConnectionBlocked");
        if (view.loading) return;
        switch (step) {
            case 0:
                if (![browser isStartPage:view.URL]) return;
                CHECK(![trust committedURLForWebView:view]);
                [view loadRequest:[NSURLRequest requestWithURL:http]];
                break;
            case 1: {
                if (![view.title isEqual:@"https://spoof.invalid"]) return;
                CHECK(identity && !identity.hidden && identity.frame.size.height > 0);
                NSString *origin = [NSString stringWithFormat:@"http://127.0.0.1:%@  ·  Not secure", final.port];
                CHECK([identity.stringValue isEqual:origin]);
                CHECK([[trust committedURLForWebView:view].absoluteString isEqual:
                       [final.absoluteString stringByAppendingString:@"page"]]);
                [view callAsyncJavaScript:
                    @"if (window.webkit?.messageHandlers?.vein || window.vein) return false;"
                     "if (frames.length !== 1) return false;"
                     "try { void frames[0].document; return false; } catch (_) {}"
                     "try { await fetch(file); return false; } catch (_) {}"
                     "location.href = 'vein://settings'; return true;"
                    arguments:@{@"file": env[@"VEIN_TRUST_LOCAL"]} inFrame:nil
                    inContentWorld:WKContentWorld.pageWorld completionHandler:^(id result, NSError *error) {
                        CHECK(!error && [result boolValue]);
                        checked = YES;
                    }];
                break;
            }
            case 2:
                if (!checked) return;
                CHECK([view.URL.port isEqual:final.port]);
                [browser.window setContentSize:browser.window.contentMinSize];
                [view loadRequest:[NSURLRequest requestWithURL:[https URLByAppendingPathComponent:@"private-path"]]];
                break;
            case 3: {
                CHECK(![view.title isEqual:@"TLS site"]);
                if (!warning || warning.hidden) return;
                CHECK([[trust committedURLForWebView:view].port isEqual:final.port]);
                CHECK([view.title isEqual:@"https://spoof.invalid"]);
                CHECK(warning.arrangedSubviews.count == 2);
                NSTextField *message = (id)warning.arrangedSubviews.firstObject;
                CHECK([message.stringValue containsString:@"certificate"]);
                CHECK([message.stringValue containsString:secureOrigin]);
                CHECK(![message.stringValue containsString:@"private-path"]);
                [browser.window.contentView layoutSubtreeIfNeeded];
                CHECK(warning.frame.size.height > 0 && view.frame.size.height > 0);
                NSButton *back = (id)warning.arrangedSubviews.lastObject;
                CHECK([back.title isEqual:@"Go Back"]);
                [back performClick:nil];
                CHECK(!Row(browser, @"VeinConnectionBlocked") || warning.hidden);
                CHECK([view.URL.port isEqual:final.port]);
                view.navigationDelegate = issuer;
                [view loadRequest:[NSURLRequest requestWithURL:https]];
                break;
            }
            case 4: {
                if (!issuer.raced || ![view.title isEqual:@"TLS site"]) return;
                CHECK(issuer.verified && view.serverTrust);
                CHECK([identity.stringValue isEqual:secureOrigin]);
                CHECK([[trust committedURLForWebView:view] isEqual:https]);
                view.navigationDelegate = trust;
                [browser loadStartPage:view];
                break;
            }
            case 5: {
                if (![browser isStartPage:view.URL]) return;
                CHECK(![trust committedURLForWebView:view] && (!identity || identity.hidden));
                checkPolicy(browser, [NSURL URLWithString:env[@"VEIN_TRUST_LOCAL"]]);
                [timer invalidate];
                VeinTestPass(browser);
                return;
            }
        }
        step++;
        fprintf(stderr, "Trust step %ld passed\n", (long)step);
    }];
}
