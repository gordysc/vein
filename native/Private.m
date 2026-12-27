#import "Private.h"
#import "Menus.h"

extern uint8_t vein_private_session(uint64_t windows, bool opening);
enum { StartSession = 1, DiscardSession = 2 };

// Main thread only. Count windows explicitly, since WebKit callbacks and
// sheets can keep a closed window or its views alive.
static WKWebsiteDataStore *sessionStore;
static NSUInteger privateWindows;

@implementation VeinPrivate {
    __weak VeinBrowser *_browser;
}

VEIN_FEATURE(VeinPrivate)

+ (VeinBrowser *)openWindow {
    if (vein_private_session(privateWindows, true) == StartSession) {
        sessionStore = WKWebsiteDataStore.nonPersistentDataStore;
    }
    return [VeinBrowser openWindowWithPrivateDataStore:sessionStore];
}

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    self = [super init];
    if (!self) return nil;
    _browser = browser;
    VeinAddMenuItem(VeinMenu(browser, @"File"), @"New Private Window", @"N",
                    NSEventModifierFlagCommand | NSEventModifierFlagShift,
                    self, @selector(newPrivateWindow:));
    if (!browser.privateBrowsing) return self;

    privateWindows++;
    browser.window.restorable = NO;
    NSButton *info = [NSButton buttonWithTitle:@"Private"
                                        image:[NSImage imageWithSystemSymbolName:@"theatermasks"
                                                        accessibilityDescription:nil]
                                       target:self action:@selector(explainPrivacy:)];
    info.toolTip = @"What does private browsing keep?";
    [info setAccessibilityLabel:@"Private browsing information"];
    [info setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                  forOrientation:NSLayoutConstraintOrientationHorizontal];
    [browser.trailingControls addArrangedSubview:info];
    return self;
}

- (void)newPrivateWindow:(id)sender {
    [VeinPrivate openWindow];
}

- (void)explainPrivacy:(id)sender {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Private browsing";
    alert.informativeText =
        @"Private windows share a temporary session separate from your normal logins. "
         "Closing the last one clears its cookies, site storage, cache and permissions. "
         "Vein keeps these visits out of history, closed tabs and session recovery.\n\n"
         "Downloads appear only in their private window until it closes. "
         "Files you save and bookmarks you add stay on disk.\n\nWebsites can still see your IP address "
         "and what you do on their sites. Signing in can identify you.";
    [alert beginSheetModalForWindow:_browser.window completionHandler:nil];
}

- (void)didCloseAllWebViews {
    if (!_browser.privateBrowsing) return;
    _browser = nil;
    BOOL discard = vein_private_session(privateWindows, false) == DiscardSession;
    privateWindows--;
    if (!discard) return;

    // Detach synchronously. A new window must never race WebKit's async purge.
    WKWebsiteDataStore *ended = sessionStore;
    sessionStore = nil;
    [VeinBrowser discardConfigurationForDataStore:ended];
    [ended removeDataOfTypes:WKWebsiteDataStore.allWebsiteDataTypes
               modifiedSince:NSDate.distantPast completionHandler:^{}];
}

@end
