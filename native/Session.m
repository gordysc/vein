#import "Session.h"
#import "Menus.h"
#import "Navigation.h"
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

// Main thread. Only the first normal window reads the previous run. An
// empty table means normal windows closed while the app remained alive.
static NSHashTable<VeinSession *> *normalSessions;
static __weak VeinSession *snapshotOwner;
// A pending choice or failed restore protects the saved profile record
// even if a different window takes over before the app restarts.
static NSDictionary *pendingRecovery;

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
    NSMapTable<WKWebView *, WKNavigation *> *_pending;
    NSMapTable<WKWebView *, WKNavigation *> *_committedLoads;
    NSMapTable<WKNavigation *, NSString *> *_provisional;
    NSMapTable<WKWebView *, NSString *> *_committed;
    NSDictionary *_latest;
    BOOL _startupWindow;
    BOOL _started;
    BOOL _restoring;
    BOOL _finished;
    BOOL _snapshotSynced;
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
        _pending = [NSMapTable weakToWeakObjectsMapTable];
        _committedLoads = [NSMapTable weakToWeakObjectsMapTable];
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
    [_pending removeAllObjects];
    [_committedLoads removeAllObjects];
    [_provisional removeAllObjects];
    [_committed removeAllObjects];
    [_closed removeAllObjects];
    _latest = nil;
    _snapshotSynced = YES;
    pendingRecovery = nil;
}

- (BOOL)canReopenClosedTab {
    NSWindow *window = _browser.window;
    NSWindow *key = NSApp.keyWindow;
    return _closed.count && !window.attachedSheet && !window.miniaturized &&
           (!key || key == window) && _browser.webView.configuration.websiteDataStore.isPersistent;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return self.canReopenClosedTab;
}

- (void)reopenClosedTab:(id)sender {
    if (!self.canReopenClosedTab) return;
    NSString *text = _closed.lastObject;
    NSURLRequest *request = [NSURLRequest requestWithURL:Destination(text)];
    WKWebView *view = [self.tabs openRequest:request background:NO];
    [_closed removeLastObject];
    // Keep the destination through an immediate reclose or a failed load.
    [_committed setObject:text forKey:view];
    [self save];
}

- (void)configureWebView:(WKWebView *)view {
    // Native same-document Back/Forward can announce the target URL before
    // moving the history cursor. WebKit signals progress when it catches
    // up, even if a slow subresource keeps the loading flag set.
    for (NSString *key in @[@"URL", @"loading", @"estimatedProgress"]) {
        [view addObserver:self forKeyPath:key options:0 context:NULL];
    }
}

// WebKit does not send a commit for pushState, replaceState or fragments.
// Only a previously eligible document may update its recorded address.
- (void)refreshDestination:(WKWebView *)view {
    NSString *previous = [_committed objectForKey:view];
    if (!previous || [_pending objectForKey:view]) return;
    // Back can change both URLs while policy is still pending, before
    // didStartProvisionalNavigation. During loading, only follow history
    // changes on a document that has committed and is fetching resources.
    if (view.loading && ![_committedLoads objectForKey:view]) return;
    // Even matching URL and currentItem can describe a failed traversal.
    VeinNavigation *navigation = [_browser featureOfClass:VeinNavigation.class];
    NSURL *url = [navigation documentItemForWebView:view].URL;
    if (!url || [previous isEqual:url.absoluteString]) return;
    // Keep GET eligibility across a temporarily unsavable history item.
    NSString *text = Destination(url.absoluteString) ? url.absoluteString : @"";
    [_committed setObject:text forKey:view];
    [self save];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if ([keyPath isEqual:@"estimatedProgress"] && ![_committedLoads objectForKey:object]) return;
    // Wait for WebKit to finish updating the back-forward list.
    dispatch_async(dispatch_get_main_queue(), ^{ [self refreshDestination:object]; });
}

- (void)willCloseWebView:(WKWebView *)view {
    for (NSString *key in @[@"URL", @"loading", @"estimatedProgress"]) {
        [view removeObserver:self forKeyPath:key];
    }
    // Back and Forward can move the history cursor before commit. Keep the
    // pending guard in place until we have captured the closed destination.
    [self refreshDestination:view];
    NSString *text = [_committed objectForKey:view];
    if (!_finished && text.length && view.configuration.websiteDataStore.isPersistent) {
        [_closed addObject:text];
        if (_closed.count > vein_closed_limit()) [_closed removeObjectAtIndex:0];
    }
    [_committed removeObjectForKey:view];
    [_pending removeObjectForKey:view];
    [_committedLoads removeObjectForKey:view];
    [_allowed removeObjectForKey:view];
}

- (void)webView:(WKWebView *)view willAllowNavigationAction:(WKNavigationAction *)action {
    NSURLRequest *request = action.request;
    NSString *method = request.HTTPMethod;
    // An empty value means observed but ineligible. A missing value means
    // unknown or explicitly cleared, even across subsequent redirects.
    NSString *text = @"";
    if (vein_session_eligible(view.configuration.websiteDataStore.isPersistent,
                              method.UTF8String, [method lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
                              request.HTTPBody || request.HTTPBodyStream,
                              action.navigationType == WKNavigationTypeFormResubmitted) &&
        Destination(request.URL.absoluteString)) {
        text = request.URL.absoluteString;
    }
    [_allowed setObject:text forKey:view];
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    [_committedLoads removeObjectForKey:view];
    [_pending setObject:navigation forKey:view];
    NSString *text = [_allowed objectForKey:view];
    if (navigation && text) [_provisional setObject:text forKey:navigation];
    [_allowed removeObjectForKey:view];
}

- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation
       withError:(NSError *)error {
    [_provisional removeObjectForKey:navigation];
    // WebKit resets the history cursor after returning from this callback.
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self->_pending objectForKey:view] != navigation) return;
        [self->_pending removeObjectForKey:view];
        [self refreshDestination:view];
    });
}

- (void)webView:(WKWebView *)view didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)navigation {
    // WebKit asks policy again before each redirect. A 303 after a POST
    // can be a new GET, while a 307 or 308 can still be a POST.
    if ([_provisional objectForKey:navigation]) {
        [_provisional setObject:[_allowed objectForKey:view] ?: @"" forKey:navigation];
    }
    [_allowed removeObjectForKey:view];
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    if ([_pending objectForKey:view] == navigation) [_pending removeObjectForKey:view];
    NSString *text = [_provisional objectForKey:navigation];
    [_provisional removeObjectForKey:navigation];
    // Reload can commit the retained page with the cursor still on a
    // failed traversal. Only save an eligible request that Trust confirmed.
    VeinTrust *trust = [_browser featureOfClass:VeinTrust.class];
    NSURL *committed = [trust committedURLForWebView:view];
    if (text.length && view.configuration.websiteDataStore.isPersistent && [text isEqual:committed.absoluteString]) {
        [_committedLoads setObject:navigation forKey:view];
        [_committed setObject:text forKey:view];
    } else {
        [_committed removeObjectForKey:view];
    }
    [self save];
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    [self refreshDestination:view];
    if ([_committedLoads objectForKey:view] == navigation) [_committedLoads removeObjectForKey:view];
}

- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation
       withError:(NSError *)error {
    if ([_committedLoads objectForKey:view] == navigation) [_committedLoads removeObjectForKey:view];
}

- (void)tabsChanged:(NSNotification *)note {
    if (note.object == self.tabs) [self save];
}

- (void)didShowWebView:(WKWebView *)view {
    if (_finished || !view.configuration.websiteDataStore.isPersistent) return;
    if (!normalSessions) {
        normalSessions = [NSHashTable weakObjectsHashTable];
        _startupWindow = YES;
        // An external URL may have claimed the initial load before us.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_started && !self->_finished) [self startInBackground:YES];
        });
    }
    [normalSessions addObject:self];
    if (!snapshotOwner) snapshotOwner = self;
    if (!_startupWindow) _started = YES;
    [self save];
}

- (void)save {
    if (snapshotOwner != self || !_started || _finished || _restoring || pendingRecovery) return;
    NSMutableArray *tabs = [NSMutableArray array];
    NSUInteger selected = 0;
    for (WKWebView *view in self.tabs.webViews) {
        NSString *text = [_committed objectForKey:view];
        if (!text.length || !view.configuration.websiteDataStore.isPersistent) continue;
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
    // A nil cache before the first write can still mean a malformed or
    // discarded snapshot on disk. Only skip known, successful writes.
    if (_snapshotSynced && (_latest == record || [_latest isEqual:record])) return;
    _latest = record;
    _snapshotSynced = [VeinProfile setObject:record forKey:SnapshotKey error:NULL];
}

- (void)finishForQuit:(BOOL)quitting {
    if (_finished) return;
    _finished = YES;
    [normalSessions removeObject:self];
    if (snapshotOwner != self) return;
    VeinSession *next = quitting ? nil : normalSessions.anyObject;
    snapshotOwner = next;
    if (next) {
        next->_snapshotSynced = NO;
        [next save];
        return;
    }
    if (!_started || pendingRecovery) return;
    // The tab feature may have torn down the strip by this point.
    NSMutableDictionary *record = nil;
    if ([VeinSession restoreOnStartup:NULL]) {
        record = [_latest mutableCopy];
        record[@"clean"] = @YES;
    }
    [VeinProfile setObject:record forKey:SnapshotKey error:NULL];
}

+ (void)prepareForQuit {
    // Save the owner's snapshot before closing windows can transfer ownership.
    [snapshotOwner finishForQuit:YES];
}

- (void)windowWillClose {
    [self finishForQuit:NO];
}

- (void)terminating:(NSNotification *)note {
    [self finishForQuit:YES];
}

- (BOOL)openInitialPage {
    if (!_startupWindow) return NO;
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
    __weak WKWebView *initial = background ? nil : _browser.webView;
    if (decision == 1) return [self restore:snapshot reusing:initial];
    if (decision == 2) {
        pendingRecovery = snapshot;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self offerRecoveryReusing:initial];
        });
        // Keep the initial view unloaded until the user decides.
        return YES;
    }
    [self save];
    return NO;
}

- (BOOL)canReuse:(WKWebView *)view {
    return view && !view.URL && !view.loading && [self.tabs.webViews containsObject:view];
}

- (void)offerRecoveryReusing:(WKWebView *)initial {
    if (_finished) return;
    if (!pendingRecovery) {
        if ([self canReuse:initial]) [_browser loadStartPage:initial];
        return;
    }
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Restore your tabs?";
    alert.informativeText = @"Vein quit unexpectedly. Starting fresh discards the previous session.";
    [alert addButtonWithTitle:@"Start Fresh"];
    [alert addButtonWithTitle:@"Restore Tabs"];
    __weak WKWebView *placeholder = initial;
    [alert beginSheetModalForWindow:_browser.window completionHandler:^(NSModalResponse response) {
        if (self->_finished) return;
        NSDictionary *snapshot = pendingRecovery;
        pendingRecovery = nil;
        WKWebView *view = [self canReuse:placeholder] ? placeholder : nil;
        if (snapshot && response == NSAlertSecondButtonReturn) {
            if ([self restore:snapshot reusing:view]) return;
        } else {
            [self save];
        }
        if (view) [self->_browser loadStartPage:view];
    }];
}

- (BOOL)restore:(NSDictionary *)snapshot reusing:(WKWebView *)initial {
    // Persist the interruption marker *before* issuing the first request.
    // If the write fails, leave the previous session untouched for retry.
    NSMutableDictionary *dirty = [snapshot mutableCopy];
    dirty[@"clean"] = @NO;
    if (![VeinProfile setObject:dirty forKey:SnapshotKey error:NULL]) {
        pendingRecovery = snapshot;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_finished || !pendingRecovery) return;
            NSAlert *alert = [NSAlert new];
            alert.messageText = @"Vein couldn’t restore your tabs";
            alert.informativeText = @"The previous session is still saved. Check available space and permissions, then restart Vein.";
            [alert beginSheetModalForWindow:self->_browser.window completionHandler:nil];
        });
        return NO;
    }
    BOOL select = initial && initial == _browser.webView;
    _latest = dirty;
    _snapshotSynced = YES;
    _restoring = YES;
    NSArray *tabs = snapshot[@"tabs"];
    NSUInteger selected = [snapshot[@"selected"] unsignedIntegerValue];
    WKWebView *selection = nil;
    for (NSUInteger i = 0; i < tabs.count; ++i) {
        NSURLRequest *request = [NSURLRequest requestWithURL:Destination(tabs[i])];
        WKWebView *view;
        if (initial && i == 0) {
            view = initial;
            [view loadRequest:request];
        } else {
            view = [self.tabs openRequest:request background:YES];
        }
        [_committed setObject:tabs[i] forKey:view];
        if (i == selected) selection = view;
    }
    if (select) [self.tabs selectWebView:selection];
    _restoring = NO;
    [self save];
    return YES;
}
@end
