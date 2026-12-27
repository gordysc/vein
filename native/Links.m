#import "Links.h"
#import "Tabs.h"

extern bool vein_accept_link(const uint8_t *, size_t);

static NSURLRequest *LinkRequest(NSString *text) {
    NSURL *url = [NSURL URLWithString:text encodingInvalidCharacters:NO];
    if (!url) return nil;
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!vein_accept_link(bytes.bytes, bytes.length)) return nil;
    return [NSURLRequest requestWithURL:url];
}

// Before the first regular window, queue Launch Services events. Later,
// an empty list means the last regular window has closed.
static BOOL started;
static NSMutableArray<NSURLRequest *> *pending;

@implementation VeinLinks {
    __weak VeinBrowser *_browser;
}
VEIN_FEATURE(VeinLinks)

+ (void)openURLs:(NSArray<NSURL *> *)urls {
    NSMutableArray<NSURLRequest *> *requests = [NSMutableArray array];
    for (NSURL *url in urls) {
        NSURLRequest *request = LinkRequest(url.absoluteString);
        if (request) [requests addObject:request];
    }
    if (!requests.count) return;

    VeinBrowser *browser = VeinBrowser.regularWindows.firstObject;
    if (browser) {
        VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
        for (NSURLRequest *request in requests) [tabs openRequest:request background:NO];
        [browser.window makeKeyAndOrderFront:nil];
        [browser.window makeFirstResponder:browser.webView];
    } else if (!started) {
        if (!pending) pending = [NSMutableArray array];
        [pending addObjectsFromArray:requests];
    } else {
        pending = requests;
        [VeinBrowser openRegularWindow];
    }
}

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    self = [super init];
    if (!self) return nil;
    if (browser.privateBrowsing) return self;
    _browser = browser;
    if (!started) {
        started = YES;
        // Launch Services sends URLs via the app delegate. A direct launch
        // can instead supply absolute URL arguments. Never submit as text.
        NSArray *args = NSProcessInfo.processInfo.arguments;
        for (NSUInteger i = 1; i < args.count; i++) {
            NSURLRequest *request = LinkRequest(args[i]);
            if (!request) continue;
            if (!pending) pending = [NSMutableArray array];
            [pending addObject:request];
        }
    }
    return self;
}

- (BOOL)hasPendingExternalURLs {
    return _browser && pending.count;
}

- (BOOL)openInitialPage {
    if (![self hasPendingExternalURLs]) return NO;
    NSArray<NSURLRequest *> *requests = pending;
    pending = nil;
    [_browser.webView loadRequest:requests.firstObject];
    VeinTabs *tabs = [_browser featureOfClass:VeinTabs.class];
    for (NSUInteger i = 1; i < requests.count; i++) {
        [tabs openRequest:requests[i] background:NO];
    }
    return YES;
}
@end
