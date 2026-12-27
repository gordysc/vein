#import "Session.h"
#import "Menus.h"
#import "Profile.h"
#import "Tabs.h"
#import "Trust.h"

extern uint8_t vein_session_startup(uint64_t, uint64_t, bool, bool);
extern uint64_t vein_session_limit(void);
extern uint64_t vein_closed_limit(void);
extern uint64_t vein_session_offset(uint64_t);
extern bool vein_session_destination(const char *, size_t);
extern bool vein_session_eligible(bool, const char *, size_t, bool, bool);

NSNotificationName const VeinStartupPreferenceDidChangeNotification = @"VeinStartupPreferenceDidChange";
static NSNotificationName const RecoveryCleared = @"VeinRecoveryCleared";
static NSString *const PreferenceKey = @"session.restoreOnStartup";
static NSString *const SnapshotKey = @"session.snapshot";

static BOOL IsBoolean(id value) {
    return [value isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static BOOL IsInteger(id value) {
    return [value isKindOfClass:NSNumber.class] && !IsBoolean(value) &&
           !CFNumberIsFloatType((__bridge CFNumberRef)value);
}

static NSURL *Destination(NSString *text) {
    if (![text isKindOfClass:NSString.class] ||
        !vein_session_destination(text.UTF8String, [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding])) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:text encodingInvalidCharacters:NO];
    return [VeinTrust isWebURL:url] && !url.user && !url.password ? url : nil;
}

// Validate the entire record before opening any tabs. No WebKit session
// state, request headers, page titles or form data cross this boundary.
static NSDictionary *ReadSnapshot(void) {
    NSDictionary *snapshot = [VeinProfile objectForKey:SnapshotKey error:NULL];
    if (![snapshot isKindOfClass:NSDictionary.class] || snapshot.count != 4 ||
        !IsInteger(snapshot[@"version"]) || ![snapshot[@"version"] isEqual:@1] ||
        !IsBoolean(snapshot[@"clean"]) || !IsInteger(snapshot[@"selected"])) return nil;
    NSArray *tabs = snapshot[@"tabs"];
    if (![tabs isKindOfClass:NSArray.class] || tabs.count > vein_session_limit()) return nil;
    for (NSString *text in tabs) {
        if (!Destination(text)) return nil;
    }
    return snapshot;
}

// #23 can take the initial page regardless of feature registration order.
@protocol VeinExternalStartup <VeinFeature>
- (BOOL)hasPendingExternalURLs;
@end

@interface VeinSession () <VeinNavigationObserver, NSMenuItemValidation>
@end

@implementation VeinSession {
    __weak VeinBrowser *_browser;
    NSMutableArray<NSString *> *_closed;
    NSMapTable<WKWebView *, NSString *> *_allowed;
    NSMapTable<WKNavigation *, NSString *> *_provisional;
    NSMapTable<WKWebView *, NSString *> *_committed;
    NSDictionary *_interrupted;
    NSDictionary *_latest;
    BOOL _started;
    BOOL _restoring;
    BOOL _finished;
}
VEIN_FEATURE(VeinSession)

+ (BOOL)restoreOnStartup:(NSError **)error {
    id value = [VeinProfile objectForKey:PreferenceKey error:error];
    return IsBoolean(value) && [value boolValue];
}

+ (BOOL)setRestoreOnStartup:(BOOL)restore error:(NSError **)error {
    if (![VeinProfile setObject:@(restore) forKey:PreferenceKey error:error]) return NO;
    [NSNotificationCenter.defaultCenter postNotificationName:VeinStartupPreferenceDidChangeNotification
                                                     object:nil];
    return YES;
}

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _closed = [NSMutableArray array];
        _allowed = [NSMapTable weakToStrongObjectsMapTable];
        _provisional = [NSMapTable weakToStrongObjectsMapTable];
        _committed = [NSMapTable weakToStrongObjectsMapTable];
        VeinAddMenuItem(VeinMenu(browser, @"History"), @"Reopen Closed Tab", @"T",
                        NSEventModifierFlagCommand | NSEventModifierFlagShift,
                        self, @selector(reopenClosedTab:));
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(tabsChanged:)
                       name:VeinTabsDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(clearRecords:) name:RecoveryCleared object:nil];
        [center addObserver:self selector:@selector(terminating:)
                       name:NSApplicationWillTerminateNotification object:nil];
    }
    return self;
}

- (VeinTabs *)tabs {
    return [_browser featureOfClass:VeinTabs.class];
}

- (BOOL)clearRecoveryData:(NSError **)error {
    if (![VeinProfile setObject:nil forKey:SnapshotKey error:error]) return NO;
    [NSNotificationCenter.defaultCenter postNotificationName:RecoveryCleared object:nil];
    return YES;
}

- (void)clearRecords:(NSNotification *)note {
    [_allowed removeAllObjects];
    [_provisional removeAllObjects];
    [_committed removeAllObjects];
    [_closed removeAllObjects];
    _latest = nil;
    _interrupted = nil;
}

- (BOOL)canReopenClosedTab {
    return _closed.count && _browser.webView.configuration.websiteDataStore.isPersistent;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return self.canReopenClosedTab;
}

- (void)reopenClosedTab:(id)sender {
    if (!self.canReopenClosedTab) return;
    NSURL *url = Destination(_closed.lastObject);
    [_closed removeLastObject];
    if (url) [self.tabs openRequest:[NSURLRequest requestWithURL:url] background:NO];
}

- (void)willCloseWebView:(WKWebView *)view {
    NSString *text = [_committed objectForKey:view];
    if (!_finished && text && view.configuration.websiteDataStore.isPersistent) {
        [_closed addObject:text];
        if (_closed.count > vein_closed_limit()) [_closed removeObjectAtIndex:0];
    }
    [_committed removeObjectForKey:view];
    [_allowed removeObjectForKey:view];
}

- (void)webView:(WKWebView *)view willAllowNavigationAction:(WKNavigationAction *)action {
    NSURLRequest *request = action.request;
    NSString *method = request.HTTPMethod;
    [_allowed removeObjectForKey:view];
    if (vein_session_eligible(view.configuration.websiteDataStore.isPersistent,
                              method.UTF8String, [method lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
                              request.HTTPBody || request.HTTPBodyStream,
                              action.navigationType == WKNavigationTypeFormResubmitted) &&
        Destination(request.URL.absoluteString)) {
        [_allowed setObject:request.URL.absoluteString forKey:view];
    }
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    NSString *text = [_allowed objectForKey:view];
    if (navigation && text) [_provisional setObject:text forKey:navigation];
    [_allowed removeObjectForKey:view];
}

- (void)webView:(WKWebView *)view didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)navigation {
    // An HTTP redirect cannot turn a GET into a POST.
    if (![_provisional objectForKey:navigation]) return;
    NSString *text = view.URL.absoluteString;
    if (Destination(text)) [_provisional setObject:text forKey:navigation];
    else [_provisional removeObjectForKey:navigation];
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    NSString *text = [_provisional objectForKey:navigation];
    [_provisional removeObjectForKey:navigation];
    if (view.configuration.websiteDataStore.isPersistent && [text isEqual:view.URL.absoluteString]) {
        [_committed setObject:text forKey:view];
    } else {
        [_committed removeObjectForKey:view];
    }
    [self save];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [_committed removeObjectForKey:view];
    [self save];
}

- (void)tabsChanged:(NSNotification *)note {
    if (note.object == self.tabs) [self save];
}

- (void)didShowWebView:(WKWebView *)view {
    if (!view.configuration.websiteDataStore.isPersistent) return;
    if (_started) {
        [self save];
    } else {
        // An external URL may have claimed the initial load before us.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_started && !self->_finished) [self startInBackground:YES];
        });
    }
}

- (void)save {
    if (!_started || _finished || _restoring || _interrupted) return;
    NSMutableArray *tabs = [NSMutableArray array];
    NSUInteger selected = 0;
    for (WKWebView *view in self.tabs.webViews) {
        NSString *text = [_committed objectForKey:view];
        if (!text || !view.configuration.websiteDataStore.isPersistent) continue;
        if (view == _browser.webView) selected = tabs.count;
        [tabs addObject:text];
    }
    NSUInteger offset = vein_session_offset(selected);
    NSRange range = NSMakeRange(offset, MIN(tabs.count, vein_session_limit()));
    NSDictionary *record = nil;
    if (tabs.count) {
        record = @{@"version": @1, @"clean": @NO, @"selected": @(selected - offset),
                   @"tabs": [tabs subarrayWithRange:range]};
    }
    if ([_latest isEqual:record]) return;
    _latest = record;
    [VeinProfile setObject:record forKey:SnapshotKey error:NULL];
}

- (void)windowWillClose {
    if (_finished) return;
    _finished = YES;
    if (!_started || _interrupted) return;
    // The tab feature may have torn down the strip by this point.
    NSMutableDictionary *record = nil;
    if ([VeinSession restoreOnStartup:NULL]) {
        record = [_latest mutableCopy];
        record[@"clean"] = @YES;
    }
    [VeinProfile setObject:record forKey:SnapshotKey error:NULL];
}

- (void)terminating:(NSNotification *)note {
    [self windowWillClose];
}

- (BOOL)openInitialPage {
    if (!_browser.webView.configuration.websiteDataStore.isPersistent) return NO;
    for (id<VeinExternalStartup> feature in _browser.features) {
        if ([feature respondsToSelector:@selector(hasPendingExternalURLs)] &&
            feature.hasPendingExternalURLs) return NO;
    }
    return [self startInBackground:NO];
}

- (BOOL)startInBackground:(BOOL)background {
    _started = YES;
    NSDictionary *snapshot = ReadSnapshot();
    NSUInteger selected = [snapshot[@"selected"] unsignedIntegerValue];
    uint8_t decision = vein_session_startup([snapshot[@"tabs"] count], selected,
                                            [snapshot[@"clean"] boolValue],
                                            [VeinSession restoreOnStartup:NULL]);
    if (decision == 1) return [self restore:snapshot background:background];
    if (decision == 2) {
        _interrupted = snapshot;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self offerRecoveryInBackground:background];
        });
        // Keep the initial view unloaded until the user decides.
        return YES;
    }
    [self save];
    return NO;
}

- (void)offerRecoveryInBackground:(BOOL)background {
    if (_finished) return;
    if (!_interrupted) {
        if (!background) [_browser loadStartPage:_browser.webView];
        return;
    }
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Restore your tabs?";
    alert.informativeText = @"Vein quit unexpectedly. If a page caused the problem, start fresh.";
    [alert addButtonWithTitle:@"Start Fresh"];
    [alert addButtonWithTitle:@"Restore Tabs"];
    [alert beginSheetModalForWindow:_browser.window completionHandler:^(NSModalResponse response) {
        NSDictionary *snapshot = self->_interrupted;
        self->_interrupted = nil;
        if (self->_finished) return;
        if (snapshot && response == NSAlertSecondButtonReturn &&
            [self restore:snapshot background:background]) return;
        [self save];
        if (!background) [self->_browser loadStartPage:self->_browser.webView];
    }];
}

- (BOOL)restore:(NSDictionary *)snapshot background:(BOOL)background {
    // Persist the interruption marker *before* issuing the first request.
    // If the write fails, do not risk an automatic crash loop.
    NSMutableDictionary *dirty = [snapshot mutableCopy];
    dirty[@"clean"] = @NO;
    if (![VeinProfile setObject:dirty forKey:SnapshotKey error:NULL]) return NO;
    _latest = dirty;
    _restoring = YES;
    NSArray *tabs = snapshot[@"tabs"];
    NSUInteger selected = [snapshot[@"selected"] unsignedIntegerValue];
    WKWebView *selection = nil;
    for (NSUInteger i = 0; i < tabs.count; ++i) {
        NSURLRequest *request = [NSURLRequest requestWithURL:Destination(tabs[i])];
        WKWebView *view;
        if (!background && i == 0) {
            view = _browser.webView;
            [view loadRequest:request];
        } else {
            view = [self.tabs openRequest:request background:YES];
        }
        [_committed setObject:tabs[i] forKey:view];
        if (i == selected) selection = view;
    }
    if (!background) [self.tabs selectWebView:selection];
    _restoring = NO;
    [self save];
    return YES;
}
@end
