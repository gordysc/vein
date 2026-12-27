#import "Editing.h"
#import "Navigation.h"
#import "Trust.h"

extern const char *vein_failure_text(int64_t urlError, bool renderer, bool detail);
typedef NS_ENUM(uint8_t, RetryAction) { BackOnly, ReloadPage, RevisitItem, OpenDestination };
extern RetryAction vein_retry_action(bool get, bool provisional, bool history);
extern bool vein_offer_back(bool get, bool provisional, bool live);
static void *FailureURLContext = &FailureURLContext;

// A failed history traversal can leave the list cursor on a different
// item from the document still displayed by WebKit.
@interface VeinRecoveryDocument : NSObject
@property(nonatomic) WKBackForwardListItem *item;
@property(nonatomic) BOOL nonGET;
@property(nonatomic) BOOL live;
@property(nonatomic) WKNavigation *restoring;
@end
@implementation VeinRecoveryDocument
@end

// One record per pending or failed top-level load. Never insert a local
// document into WebKit's history or give page scripts access to these controls.
@interface VeinLoad : NSObject
@property(nonatomic) WKNavigation *navigation;
@property(nonatomic) NSURL *destination;
@property(nonatomic) NSString *title;
@property(nonatomic) NSString *advice;
@property(nonatomic) BOOL nonGET;
@property(nonatomic) BOOL history;
@property(nonatomic) BOOL reload;
@property(nonatomic) VeinRecoveryDocument *previous;
@property(nonatomic) WKBackForwardListItem *beforeTraversal;
@property(nonatomic) WKBackForwardListItem *selected;
@property(nonatomic) WKBackForwardListItem *historyTarget;
@property(nonatomic) RetryAction retry;
@property(nonatomic) BOOL offerBack;
- (void)rememberTargetInView:(WKWebView *)view document:(VeinRecoveryDocument *)document;
@end
@implementation VeinLoad
// Depending on WebKit timing the cursor may move during policy or at
// provisional start, then roll back before the failure callback.
- (void)rememberTargetInView:(WKWebView *)view document:(VeinRecoveryDocument *)document {
    if (!self.history || self.historyTarget) return;
    WKBackForwardListItem *cursor = view.backForwardList.currentItem;
    if (cursor != document.item && [cursor.URL isEqual:self.destination]) self.historyTarget = cursor;
}
@end

@interface VeinErrors : NSObject <VeinNavigationObserver>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, VeinLoad *> *loads;
@property(nonatomic) NSMapTable<WKWebView *, VeinLoad *> *pending;
@property(nonatomic) NSMapTable<WKWebView *, VeinRecoveryDocument *> *documents;
@property(nonatomic) NSHashTable<WKWebView *> *dirtyViews;
@property(nonatomic) BOOL syncScheduled;
@property(nonatomic) NSStackView *panel;
@property(nonatomic) NSTextField *headingField;
@property(nonatomic) NSTextField *addressField;
@property(nonatomic) NSTextField *adviceField;
@property(nonatomic) NSStackView *actionsRow;
@property(nonatomic) NSButton *backButton;
@property(nonatomic) NSButton *retryButton;
@property(nonatomic, weak) NSView *panelContainer;
@property(nonatomic) NSArray<NSLayoutConstraint *> *panelConstraints;
@property(nonatomic) BOOL panelVisible;
@property(nonatomic) BOOL showingBack;
@property(nonatomic) BOOL showingRetry;
@end

@implementation VeinErrors
VEIN_FEATURE(VeinErrors)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _loads = [NSMapTable weakToStrongObjectsMapTable];
        _pending = [NSMapTable weakToStrongObjectsMapTable];
        _documents = [NSMapTable weakToStrongObjectsMapTable];
        _dirtyViews = [NSHashTable weakObjectsHashTable];
    }
    return self;
}

- (void)configureWebView:(WKWebView *)view {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(navigationRequested:)
                                               name:VeinNavigationRequested object:view];
    [view addObserver:self forKeyPath:@"URL" options:0 context:FailureURLContext];
    [view addObserver:self forKeyPath:@"loading" options:0 context:FailureURLContext];
}

- (void)navigationRequested:(NSNotification *)notification {
    WKWebView *view = notification.object;
    if ([self.loads objectForKey:view].title) [self clear:view];
}

- (void)webView:(WKWebView *)view willAllowNavigationAction:(WKNavigationAction *)action {
    VeinLoad *next = [VeinLoad new];
    next.nonGET = ![action.request.HTTPMethod isEqual:@"GET"] ||
                  action.navigationType == WKNavigationTypeFormResubmitted;
    next.history = action.navigationType == WKNavigationTypeBackForward;
    next.reload = action.navigationType == WKNavigationTypeReload;
    next.destination = action.request.URL;
    // A cross-document traversal can move the cursor before WebKit asks
    // for permission. Undo that speculative move on the retained document.
    if (next.history) {
        VeinLoad *load = [self.loads objectForKey:view];
        VeinRecoveryDocument *document = [self.documents objectForKey:view];
        WKBackForwardListItem *cursor = view.backForwardList.currentItem;
        if (load.navigation && load.beforeTraversal && document.item == cursor &&
            [document.item.URL isEqual:next.destination]) {
            document.item = load.beforeTraversal;
        }
        [next rememberTargetInView:view document:document];
    }
    [self.pending setObject:next forKey:view];
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    [self.dirtyViews removeObject:view];
    [self clear:view];
    VeinLoad *load = [self.pending objectForKey:view] ?: [VeinLoad new];
    [self.pending removeObjectForKey:view];
    load.navigation = navigation;
    load.previous = [self.documents objectForKey:view];
    load.destination = load.destination ?: view.URL;
    [load rememberTargetInView:view document:load.previous];
    [self.loads setObject:load forKey:view];
}

- (void)webView:(WKWebView *)view didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)navigation {
    VeinLoad *load = [self.loads objectForKey:view];
    if (!load || load.title || load.navigation != navigation) return;
    // A 303 may turn a POST into GET. A 307 or 308 preserves the method.
    VeinLoad *redirect = [self.pending objectForKey:view];
    if (redirect) load.nonGET = redirect.nonGET;
    load.destination = redirect.destination ?: view.URL ?: load.destination;
    [self.pending removeObjectForKey:view];
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    [self.dirtyViews removeObject:view];
    VeinLoad *load = [self.loads objectForKey:view];
    VeinRecoveryDocument *document = [VeinRecoveryDocument new];
    document.item = view.backForwardList.currentItem;
    // Reload can refresh the retained page while the cursor still points
    // to an interrupted history traversal. Keep that page's actual item.
    if (load.reload && [view.URL isEqual:load.previous.item.URL]) {
        document.item = load.previous.item;
    }
    document.nonGET = !load || load.navigation != navigation || load.nonGET;
    document.live = YES;
    [self.documents setObject:document forKey:view];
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
    // Back already restored the cursor. If the network is still down, the
    // retained page is usable without a second trip through the error panel.
    if (provisional && navigation && load.previous.restoring == navigation && load.previous.live &&
        load.previous.item == view.backForwardList.currentItem) {
        load.previous.restoring = nil;
        [self clear:view];
        return;
    }
    NSInteger code = [error.domain isEqualToString:NSURLErrorDomain] ? error.code : 0;
    NSURL *url = error.userInfo[NSURLErrorFailingURLErrorKey] ?: load.destination ?: view.URL;
    [self showFailure:view destination:url code:code renderer:NO provisional:provisional];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [self.dirtyViews removeObject:view];
    VeinRecoveryDocument *document = [self.documents objectForKey:view];
    document.live = NO;
    [self.pending removeObjectForKey:view];
    NSURL *url = document.item.URL ?: view.URL ?: view.backForwardList.currentItem.URL;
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
    if (load.history && !load.historyTarget && load.selected != load.previous.item) {
        load.historyTarget = load.selected;
    }
    load.retry = vein_retry_action(!load.nonGET, provisional, load.historyTarget != nil);
    load.offerBack = vein_offer_back(!load.nonGET, provisional, load.previous.live);
    [self.loads setObject:load forKey:view];
    if (view == self.browser.webView) [self didShowWebView:view];
}

- (void)scheduleDocumentSyncForWebView:(WKWebView *)view {
    [self.dirtyViews addObject:view];
    if (self.syncScheduled) return;
    self.syncScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf drainDirtyViews];
    });
}

- (void)drainDirtyViews {
    self.syncScheduled = NO;
    if (!self.dirtyViews.count) return;
    VeinBrowser *browser = self.browser;
    NSArray<WKWebView *> *views = self.dirtyViews.allObjects;
    [self.dirtyViews removeAllObjects];
    if (!browser) return;
    for (VeinWebView *view in views) {
        if (view.browser != browser) continue;
        VeinRecoveryDocument *document = [self.documents objectForKey:view];
        if (!document.live) continue;
        WKBackForwardListItem *item = view.backForwardList.currentItem;
        if (![item.URL isEqual:view.URL]) continue;
        VeinLoad *current = [self.loads objectForKey:view];
        // A committed page can push a route while subresources still load.
        // Remember its previous entry until we know this is a local change.
        if (view.loading) {
            if (!current.navigation || current.previous == document || [self.pending objectForKey:view]) continue;
            if (item != document.item) current.beforeTraversal = document.item;
        }
        document.item = item;
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if (context != FailureURLContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    // Follow the retained document, even if didFinish clears the load before
    // this runs. Page scripts changing history must never dismiss our panel.
    WKWebView *view = object;
    VeinRecoveryDocument *document = [self.documents objectForKey:view];
    if (!document.live) return;
    [self scheduleDocumentSyncForWebView:view];
}

- (void)restore:(VeinRecoveryDocument *)document inView:(WKWebView *)view
           load:(VeinLoad *)load {
    // The retained page can change its history after the failure. Only
    // invalidate a confirmation if navigation changes while the sheet is up.
    WKBackForwardListItem *cursor = view.backForwardList.currentItem;
    void (^restore)(void) = ^{
        if (view != self.browser.webView || [self.loads objectForKey:view] != load ||
            cursor != view.backForwardList.currentItem) return;
        if (document.item && document.item != cursor) {
            document.restoring = [view goToBackForwardListItem:document.item];
            // A move back to a fragment may never start a provisional load.
            if (document.restoring && document.live && [self.loads objectForKey:view] == load) {
                [self clear:view];
            }
        } else if (![view reload] && !document.nonGET) {
            [self openDestination:load inView:view];
        }
    };
    if (!document.nonGET) {
        restore();
        return;
    }
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Resubmit this form?";
    alert.informativeText = @"Showing this page again may repeat an action, such as placing an order.";
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Resubmit"];
    [alert beginSheetModalForWindow:view.window completionHandler:^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn) restore();
    }];
}

- (VeinLoad *)recoveryForView:(WKWebView *)view {
    VeinLoad *load = [self.loads objectForKey:view];
    // pushState can add an entry without changing URL or loading. Refresh
    // only the live document, never a failed traversal's original target.
    VeinRecoveryDocument *document = [self.documents objectForKey:view];
    WKBackForwardListItem *cursor = view.backForwardList.currentItem;
    if (document.live && cursor != load.selected && [cursor.URL isEqual:view.URL]) {
        document.item = cursor;
    }
    return load;
}

- (void)retry:(NSButton *)sender {
    WKWebView *view = self.browser.webView;
    VeinLoad *load = [self recoveryForView:view];
    if (!load.title || load.retry == BackOnly) return;
    [self.browser prepareForNavigationCommand];
    if (load.retry == RevisitItem) {
        // A retained page can discard a failed Forward entry with pushState.
        // Navigating to a detached item can leave WebKit on the wrong route.
        WKBackForwardList *list = view.backForwardList;
        WKBackForwardListItem *target = load.historyTarget;
        if ((list.currentItem == target || [list.backList containsObject:target] ||
             [list.forwardList containsObject:target]) && [view goToBackForwardListItem:target]) return;
    }
    if (load.retry == ReloadPage) {
        [self restore:[self.documents objectForKey:view] inView:view load:load];
        return;
    }
    [self openDestination:load inView:view];
}

- (void)openDestination:(VeinLoad *)load inView:(WKWebView *)view {
    if (load.destination) {
        VeinNavigation *navigation = [self.browser featureOfClass:VeinNavigation.class];
        [navigation openURL:load.destination];
    } else {
        [self.browser loadStartPage:view];
    }
}

- (void)back:(NSButton *)sender {
    WKWebView *view = self.browser.webView;
    VeinLoad *load = [self recoveryForView:view];
    if (!load.offerBack) return;
    [self.browser prepareForNavigationCommand];
    if (!load.previous.live) {
        [self.browser loadStartPage:view];
    } else if (load.previous.item != view.backForwardList.currentItem) {
        [self restore:load.previous inView:view load:load];
    } else {
        [self clear:view];
    }
}

- (void)clear:(WKWebView *)view {
    if (view == self.browser.webView && self.panelVisible) {
        BOOL editing = self.browser.addressField.currentEditor != nil;
        [self willHideWebView:view];
        if (!editing) [view.window makeFirstResponder:view];
    }
    [self.loads removeObjectForKey:view];
}

- (void)stopObserving:(WKWebView *)view {
    [NSNotificationCenter.defaultCenter removeObserver:self name:VeinNavigationRequested object:view];
    [view removeObserver:self forKeyPath:@"URL" context:FailureURLContext];
    [view removeObserver:self forKeyPath:@"loading" context:FailureURLContext];
}

- (void)transferWebView:(WKWebView *)view toFeature:(VeinErrors *)destination {
    BOOL dirty = [self.dirtyViews containsObject:view];
    [self.dirtyViews removeObject:view];
    [self stopObserving:view];
    VeinMoveRecord(self.documents, destination.documents, view);
    VeinMoveRecord(self.pending, destination.pending, view);
    VeinMoveRecord(self.loads, destination.loads, view);
    [destination configureWebView:view];
    if (dirty) [destination scheduleDocumentSyncForWebView:view];
}

- (void)willCloseWebView:(WKWebView *)view {
    [self.dirtyViews removeObject:view];
    [self stopObserving:view];
    [self.documents removeObjectForKey:view];
    [self.pending removeObjectForKey:view];
    [self clear:view];
}

- (void)windowWillClose {
    [self.dirtyViews removeAllObjects];
    if (self.panelVisible) {
        [self.panel removeFromSuperview];
        self.panelVisible = NO;
    }
}

- (void)ensurePanel {
    if (self.panel) return;
    NSTextField *heading = [NSTextField labelWithString:@""];
    heading.font = [NSFont preferredFontForTextStyle:NSFontTextStyleTitle1 options:@{}];
    NSTextField *advice = [NSTextField wrappingLabelWithString:@""];
    advice.alignment = NSTextAlignmentCenter;
    NSTextField *address = [NSTextField labelWithString:@""];
    address.lineBreakMode = NSLineBreakByTruncatingMiddle;
    address.textColor = NSColor.secondaryLabelColor;
    address.selectable = YES;
    address.identifier = @"VeinFailureDestination";

    NSButton *retry = [NSButton buttonWithTitle:@"Retry" target:self action:@selector(retry:)];
    NSButton *back = [NSButton buttonWithTitle:@"Back" target:self action:@selector(back:)];
    NSStackView *actions = [NSStackView stackViewWithViews:@[]];
    NSStackView *panel = [NSStackView stackViewWithViews:@[heading, address, advice, actions]];
    panel.orientation = NSUserInterfaceLayoutOrientationVertical;
    panel.alignment = NSLayoutAttributeCenterX;
    panel.spacing = 12;
    panel.identifier = @"VeinFailure";
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.accessibilityRole = NSAccessibilityGroupRole;
    panel.accessibilityLabel = @"Vein page error";
    [panel.widthAnchor constraintLessThanOrEqualToConstant:520].active = YES;

    self.headingField = heading;
    self.adviceField = advice;
    self.addressField = address;
    self.actionsRow = actions;
    self.backButton = back;
    self.retryButton = retry;
    self.panel = panel;
}

- (void)willHideWebView:(WKWebView *)view {
    if (!self.panelVisible) return;
    if (self.addressField.currentEditor) [self.addressField abortEditing];
    [self.panel removeFromSuperview];
    self.panelVisible = NO;
    view.hidden = NO;
}

- (void)didShowWebView:(WKWebView *)view {
    VeinLoad *load = [self.loads objectForKey:view];
    if (!load.title || self.panelVisible) return;

    [self ensurePanel];
    if (![self.headingField.stringValue isEqualToString:load.title]) {
        self.headingField.stringValue = load.title;
    }
    NSString *destination = load.destination.absoluteString ?: @"Vein start page";
    if (![self.addressField.stringValue isEqualToString:destination]) {
        self.addressField.stringValue = destination;
    }
    NSString *advice = load.advice ?: @"";
    if (![self.adviceField.stringValue isEqualToString:advice]) {
        self.adviceField.stringValue = advice;
    }
    BOOL offerBack = load.offerBack;
    BOOL offerRetry = load.retry != BackOnly;
    if (offerBack != self.showingBack || offerRetry != self.showingRetry) {
        if (self.backButton.superview) {
            [self.actionsRow removeArrangedSubview:self.backButton];
            [self.backButton removeFromSuperview];
        }
        if (self.retryButton.superview) {
            [self.actionsRow removeArrangedSubview:self.retryButton];
            [self.retryButton removeFromSuperview];
        }
        if (offerBack) [self.actionsRow addArrangedSubview:self.backButton];
        if (offerRetry) [self.actionsRow addArrangedSubview:self.retryButton];
        self.showingBack = offerBack;
        self.showingRetry = offerRetry;
    }

    BOOL editing = self.browser.addressField.currentEditor != nil;
    view.hidden = YES;
    NSView *container = view.superview;
    if (container) {
        [container addSubview:self.panel];
        if (self.panelContainer != container) {
            self.panelContainer = container;
            self.panelConstraints = @[
                [self.panel.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
                [self.panel.centerYAnchor constraintEqualToAnchor:container.centerYAnchor],
                [self.panel.widthAnchor constraintLessThanOrEqualToAnchor:container.widthAnchor constant:-40],
            ];
        }
        [NSLayoutConstraint activateConstraints:self.panelConstraints];
    }
    self.panelVisible = YES;
    if (!editing) [view.window makeFirstResponder:load.retry == BackOnly ? self.backButton : self.retryButton];
    NSAccessibilityPostNotificationWithUserInfo(view.window, NSAccessibilityAnnouncementRequestedNotification, @{
        NSAccessibilityAnnouncementKey: load.title,
        NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh),
    });
}
@end
