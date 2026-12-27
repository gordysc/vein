#import "Session.h"
#import "Editing.h"
#import "Links.h"
#import "Menus.h"
#import "Navigation.h"
#import "Profile.h"
#import "Tabs.h"
#import "Trust.h"

extern uint8_t vein_session_startup(uint64_t, bool, bool);
extern uint64_t vein_session_limit(void);
extern uint64_t vein_closed_limit(void);
extern uint64_t vein_session_offset(uint64_t, uint64_t);
extern bool vein_session_destination(const char *, size_t);
extern bool vein_session_eligible(bool, const char *, size_t, bool, bool);

NSNotificationName const VeinStartupPreferenceDidChangeNotification = @"VeinStartupPreferenceDidChange";
static NSNotificationName const RecoveryCleared = @"VeinRecoveryCleared";
static NSString *const PreferenceKey = @"session.restoreOnStartup";
static NSString *const SnapshotKey = @"session.snapshot";

// Main thread. One record per process, with writes suspended until the
// startup choice is known and while constructing the recovered windows.
static BOOL started;
static BOOL restoring;
static BOOL quitting;
static NSDictionary *pendingRecovery;
static NSDictionary *latest;
static BOOL snapshotSynced;
static NSTimer *saveTimer;
static BOOL deferredSave;
static const NSTimeInterval SaveCoalesceInterval = 0.25;

static void CancelPendingSave(void) {
    [saveTimer invalidate];
    saveTimer = nil;
    deferredSave = NO;
}

static BOOL AnyRegularTabsDragging(void) {
    for (VeinBrowser *browser in VeinBrowser.regularWindows) {
        VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
        if (tabs.dragging) return YES;
    }
    return NO;
}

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
    if (![snapshot isKindOfClass:NSDictionary.class] || !IsInteger(snapshot[@"version"]) ||
        !IsBoolean(snapshot[@"clean"])) return nil;
    if ([snapshot[@"version"] isEqual:@1] && snapshot.count == 4 &&
        snapshot[@"selected"] && snapshot[@"tabs"]) {
        NSDictionary *window = @{@"selected": snapshot[@"selected"], @"tabs": snapshot[@"tabs"]};
        snapshot = @{@"version": @2, @"clean": snapshot[@"clean"], @"windows": @[window]};
    }
    NSArray *windows = snapshot[@"windows"];
    NSUInteger remaining = vein_session_limit();
    if (![snapshot[@"version"] isEqual:@2] || snapshot.count != 3 ||
        ![windows isKindOfClass:NSArray.class] || windows.count > remaining) return nil;
    for (NSDictionary *window in windows) {
        if (![window isKindOfClass:NSDictionary.class] || window.count != (window[@"pinned"] ? 3 : 2) ||
            !IsInteger(window[@"selected"])) return nil;
        NSArray *tabs = window[@"tabs"];
        if (![tabs isKindOfClass:NSArray.class] || tabs.count > remaining ||
            [window[@"selected"] unsignedIntegerValue] >= tabs.count) return nil;
        // Pinned indexes must describe a leading group in the saved order.
        NSArray *pins = window[@"pinned"];
        if (pins && (![pins isKindOfClass:NSArray.class] || pins.count > tabs.count)) return nil;
        for (NSUInteger i = 0; i < pins.count; ++i) {
            if (!IsInteger(pins[i]) || ![pins[i] isEqual:@(i)]) return nil;
        }
        remaining -= tabs.count;
        for (NSString *text in tabs) {
            if (!Destination(text)) return nil;
        }
    }
    return snapshot;
}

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
    BOOL _startupWindow;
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
    }
    return self;
}

- (VeinTabs *)tabs {
    return [_browser featureOfClass:VeinTabs.class];
}

- (BOOL)clearRecoveryData:(NSError **)error {
    if (![VeinProfile setObject:nil forKey:SnapshotKey error:error]) return NO;
    CancelPendingSave();
    latest = nil;
    snapshotSynced = YES;
    pendingRecovery = nil;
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
    [self saveNow];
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
    [self saveNow];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if ([keyPath isEqual:@"estimatedProgress"] && ![_committedLoads objectForKey:object]) return;
    // Wait for WebKit to finish updating the back-forward list.
    VeinWebView *view = object;
    dispatch_async(dispatch_get_main_queue(), ^{
        VeinSession *session = [view.browser featureOfClass:VeinSession.class];
        [session refreshDestination:view];
    });
}

- (void)stopObserving:(WKWebView *)view {
    for (NSString *key in @[@"URL", @"loading", @"estimatedProgress"]) {
        [view removeObserver:self forKeyPath:key];
    }
}

- (void)transferWebView:(WKWebView *)view toFeature:(VeinSession *)destination {
    [self stopObserving:view];
    WKNavigation *navigation = [_pending objectForKey:view];
    if (navigation) VeinMoveRecord(_provisional, destination->_provisional, navigation);
    VeinMoveRecord(_pending, destination->_pending, view);
    VeinMoveRecord(_allowed, destination->_allowed, view);
    VeinMoveRecord(_committedLoads, destination->_committedLoads, view);
    VeinMoveRecord(_committed, destination->_committed, view);
    [destination configureWebView:view];
}

- (void)willCloseWebView:(WKWebView *)view {
    [self stopObserving:view];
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
        VeinBrowser *owner = ((VeinWebView *)view).browser;
        VeinSession *session = [owner featureOfClass:VeinSession.class];
        if (!session || [session->_pending objectForKey:view] != navigation) return;
        [session->_pending removeObjectForKey:view];
        [session refreshDestination:view];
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
    [self saveNow];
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
    if (note.object == self.tabs) [self scheduleSave];
}

- (void)didShowWebView:(WKWebView *)view {
    if (_finished || !view.configuration.websiteDataStore.isPersistent) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        self->_startupWindow = YES;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:VeinSession.class selector:@selector(windowsChanged:)
                       name:VeinOpenBrowsersDidChangeNotification object:nil];
        [center addObserver:VeinSession.class selector:@selector(tabsDidEndDragging:)
                       name:VeinTabsDidEndDraggingNotification object:nil];
        [center addObserver:VeinSession.class selector:@selector(terminating:)
                       name:NSApplicationWillTerminateNotification object:nil];
        // An external URL may have claimed the initial load before us.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!started && !self->_finished) [self startInBackground:YES];
        });
    });
    [self scheduleSave];
}

- (NSDictionary *)windowRecord {
    NSMutableArray *tabs = [NSMutableArray array];
    NSUInteger selected = 0;
    NSUInteger pins = self.tabs.pinnedCount;
    NSUInteger pinnedCount = 0;
    NSArray *views = self.tabs.webViews;
    for (NSUInteger i = 0; i < views.count; ++i) {
        WKWebView *view = views[i];
        NSString *text = [_committed objectForKey:view];
        if (!text.length || !view.configuration.websiteDataStore.isPersistent) continue;
        if (i < pins) ++pinnedCount;
        if (view == _browser.webView) selected = tabs.count;
        [tabs addObject:text];
    }
    return tabs.count ? @{@"selected": @(selected), @"tabs": tabs, @"pinnedCount": @(pinnedCount)} : nil;
}

// Reserve a selection in each eligible window first. Spend the remaining
// slots in most-recent order, preserving a contiguous range in each strip.
+ (NSArray *)boundedWindows:(NSArray *)windows {
    NSUInteger remaining = vein_session_limit();
    NSUInteger count = MIN(windows.count, remaining);
    NSMutableArray *result = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; ++i) {
        NSDictionary *window = windows[i];
        NSArray *tabs = window[@"tabs"];
        NSUInteger selected = [window[@"selected"] unsignedIntegerValue];
        NSUInteger reserved = count - i - 1;
        NSUInteger length = MIN(tabs.count, remaining - reserved);
        NSUInteger offset = vein_session_offset(selected, length);
        NSRange range = NSMakeRange(offset, length);
        NSRange pins = NSMakeRange(0, [window[@"pinnedCount"] unsignedIntegerValue]);
        NSUInteger countPinned = NSIntersectionRange(range, pins).length;
        NSMutableDictionary *record = [@{@"selected": @(selected - offset),
                                          @"tabs": [tabs subarrayWithRange:range]} mutableCopy];
        if (countPinned) {
            NSMutableArray *indexes = [NSMutableArray array];
            for (NSUInteger j = 0; j < countPinned; ++j) [indexes addObject:@(j)];
            record[@"pinned"] = indexes;
        }
        [result addObject:record];
        remaining -= length;
    }
    return result;
}

+ (void)saveSnapshot {
    if (!started || restoring || pendingRecovery) return;
    NSMutableArray *windows = [NSMutableArray array];
    if (!quitting || [self restoreOnStartup:NULL]) {
        for (VeinBrowser *browser in VeinBrowser.regularWindows) {
            VeinSession *session = [browser featureOfClass:self];
            NSDictionary *window = [session windowRecord];
            if (window) [windows addObject:window];
            if (windows.count == vein_session_limit()) break;
        }
    }
    NSDictionary *record = windows.count ? @{@"version": @2, @"clean": @(quitting),
                                            @"windows": [self boundedWindows:windows]} : nil;
    // A nil cache before the first write can still mean a malformed or
    // discarded snapshot on disk. Only skip known, successful writes.
    if (snapshotSynced && (latest == record || [latest isEqual:record])) return;
    latest = record;
    snapshotSynced = [VeinProfile setObject:record forKey:SnapshotKey error:NULL];
}

+ (void)flushSnapshot {
    CancelPendingSave();
    [self saveSnapshot];
}

+ (void)scheduleSave {
    if (!started || restoring || pendingRecovery || quitting) return;
    if (AnyRegularTabsDragging()) {
        [saveTimer invalidate];
        saveTimer = nil;
        deferredSave = YES;
        return;
    }
    deferredSave = YES;
    NSDate *fireDate = [NSDate dateWithTimeIntervalSinceNow:SaveCoalesceInterval];
    if (saveTimer.valid) {
        saveTimer.fireDate = fireDate;
        return;
    }
    saveTimer = [NSTimer timerWithTimeInterval:SaveCoalesceInterval repeats:NO block:^(__unused NSTimer *timer) {
        saveTimer = nil;
        if (!deferredSave || quitting) {
            deferredSave = NO;
            return;
        }
        if (AnyRegularTabsDragging()) return;
        deferredSave = NO;
        [self saveSnapshot];
    }];
    // Keep coalesced saves out of NSEventTrackingRunLoopMode during drags and menus.
    [NSRunLoop.mainRunLoop addTimer:saveTimer forMode:NSDefaultRunLoopMode];
}

- (void)scheduleSave {
    if (!_finished && !quitting && !_browser.privateBrowsing) [VeinSession scheduleSave];
}

- (void)saveNow {
    if (!_finished && !quitting && !_browser.privateBrowsing) [VeinSession flushSnapshot];
}

+ (void)windowsChanged:(NSNotification *)note {
    if (!quitting) [self scheduleSave];
}

+ (void)tabsDidEndDragging:(NSNotification *)note {
    if (deferredSave && !quitting) [self scheduleSave];
}

+ (void)prepareForQuit {
    // Freeze the complete layout only once Quit has been approved. Subsequent
    // removal notifications belong to teardown, not explicit window closes.
    if (quitting) return;
    quitting = YES;
    [self flushSnapshot];
}

- (void)windowWillClose {
    _finished = YES;
    if (!quitting && !_browser.privateBrowsing) [VeinSession flushSnapshot];
}

+ (void)terminating:(NSNotification *)note {
    [self prepareForQuit];
}

- (BOOL)openInitialPage {
    if (!_startupWindow) return restoring && !_browser.privateBrowsing;
    VeinLinks *links = [_browser featureOfClass:VeinLinks.class];
    if (links.hasPendingExternalURLs) return NO;
    return [self startInBackground:NO];
}

- (BOOL)startInBackground:(BOOL)background {
    started = YES;
    NSDictionary *snapshot = ReadSnapshot();
    uint8_t decision = vein_session_startup([snapshot[@"windows"] count],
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
    [self saveNow];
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
            [self saveNow];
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
    CancelPendingSave();
    latest = dirty;
    snapshotSynced = YES;
    restoring = YES;
    // The startup browser owns the front window and any incoming links.
    // Create the rest back to front. Browser uses the current display.
    NSArray *windows = snapshot[@"windows"];
    for (NSUInteger i = windows.count; i > 1; --i) {
        VeinBrowser *browser = [VeinBrowser openRegularWindow];
        VeinSession *session = [browser featureOfClass:VeinSession.class];
        [session restoreWindow:windows[i - 1] reusing:browser.webView];
    }
    [self restoreWindow:windows.firstObject reusing:initial];
    // Automatic startup runs before showWindow:. Its insertion will save
    // the completed layout. A prompt or external link runs after insertion.
    BOOL registered = [VeinBrowser.regularWindows containsObject:_browser];
    if (registered && windows.count > 1) [_browser showWindow:nil];
    restoring = NO;
    if (registered) [self saveNow];
    return YES;
}

- (void)restoreWindow:(NSDictionary *)window reusing:(WKWebView *)initial {
    BOOL select = initial && initial == _browser.webView;
    NSArray *tabs = window[@"tabs"];
    NSUInteger selected = [window[@"selected"] unsignedIntegerValue];
    NSMutableArray *urls = [NSMutableArray arrayWithCapacity:tabs.count];
    for (NSString *text in tabs) [urls addObject:Destination(text)];
    NSArray *views = [self.tabs restoreURLs:urls pinnedCount:[window[@"pinned"] count] reusing:initial];
    // Keep recovery eligibility separate from the live strip. Clearing
    // recovery forgets these records without closing open, unloaded tabs.
    for (NSUInteger i = 0; i < tabs.count; ++i) {
        [_committed setObject:tabs[i] forKey:views[i]];
    }
    if (select) [self.tabs selectWebView:views[selected]];
}
@end
