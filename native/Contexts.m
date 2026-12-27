#import "Contexts.h"
#import "Editing.h"
#import "Navigation.h"
#import "Tabs.h"
#import "Transfers.h"
#import "Trust.h"

extern bool vein_context_allow_popup(bool active, bool busy, bool web, bool blank);
extern bool vein_context_allow_prompt(bool active, bool busy, bool spent);
extern bool vein_context_external(const char *scheme, size_t length, bool webOrigin);
typedef NS_ENUM(uint8_t, LeaveDecision) { LeaveAllow, LeaveDeny, LeaveWait, LeaveAsk };
extern LeaveDecision vein_context_leave(bool edited, bool submitting, bool fragment,
                                       bool approved, bool spent, bool active);

// WKUIDelegate has no public beforeunload callback. Observe trusted edits
// in an isolated world. Never collect field names, values or keystrokes.
static NSString *const observeForm =
    @"(() => {"
    "  const send = state => window.webkit.messageHandlers.veinForm.postMessage(state);"
    "  for (const type of ['pointerdown', 'keydown'])"
    "    addEventListener(type, event => { if (event.isTrusted && !event.repeat) send('interaction'); }, true);"
    "  addEventListener('click', event => {"
    "    if (event.isTrusted && event.detail === 0) send('interaction');"
    "  }, true);"
    "  if (window !== top) return;"
    "  const edited = new Set();"
    "  const prune = form => {"
    "    for (const field of edited)"
    "      if (!field.isConnected || field.form === form) edited.delete(field);"
    "    if (!edited.size) { observer.disconnect(); send('clean'); }"
    "  };"
    "  const observer = new MutationObserver(() => prune());"
    "  addEventListener('input', event => {"
    "    const field = event.composedPath()[0];"
    "    if (!event.isTrusted || !field.matches('input, textarea, select')) return;"
    "    if (!edited.size) {"
    "      observer.observe(document, { childList:true, subtree:true });"
    "      send('edited');"
    "    }"
    "    edited.add(field);"
    "  }, true);"
    "  addEventListener('reset', event => {"
    "    setTimeout(() => { if (!event.defaultPrevented) prune(event.target); });"
    "  }, true);"
    "  addEventListener('submit', event => {"
    "    if (!event.isTrusted) return;"
    "    const target = event.submitter?.formTarget || Element.prototype.getAttribute.call(event.target, 'target');"
    "    const sameTab = !target || ['_self','_top','_parent'].includes(target.toLowerCase());"
    "    send(sameTab && [...edited].every(f => f.form === event.target) ? 'submit' : 'other');"
    "    setTimeout(() => { if (event.defaultPrevented) send('other'); });"
    "  }, true);"
    "  addEventListener('pageshow', event => { if (event.persisted && edited.size) send('edited'); });"
    "})();";

static NSString *webOrigin(WKFrameInfo *frame) {
    WKSecurityOrigin *origin = frame.securityOrigin;
    if (!origin.host.length || !([origin.protocol isEqual:@"https"] || [origin.protocol isEqual:@"http"])) {
        return nil;
    }
    NSString *port = origin.port ? [NSString stringWithFormat:@":%ld", (long)origin.port] : @"";
    return [NSString stringWithFormat:@"%@://%@%@", origin.protocol, origin.host, port];
}

typedef void (^LeaveCompletion)(BOOL);
static NSUInteger editGeneration;

@interface VeinPageContext : NSObject
@property(nonatomic) BOOL popup;
@property(nonatomic, weak) WKWebView *opener;
@property(nonatomic) BOOL edited;
@property(nonatomic) BOOL submitting;
@property(nonatomic) BOOL dialogSpent;
@property(nonatomic) BOOL leaveSpent;
@property(nonatomic) BOOL historyUncertain;
@property(nonatomic) WKNavigation *provisional;
@property(nonatomic) BOOL approved;
@property(nonatomic, copy) LeaveCompletion pending;
@end

@implementation VeinPageContext
@end

@interface VeinContexts () <VeinNavigationObserver, VeinTabClosePolicy, WKScriptMessageHandler>
@end

@implementation VeinContexts {
    __weak VeinBrowser *_browser;
    NSMapTable<WKWebView *, VeinPageContext *> *_pages;
    id _monitor;
    NSAlert *_sheet;
    __weak WKWebView *_owner;
    BOOL _closing;
    BOOL _confirmingClose;
}

VEIN_FEATURE(VeinContexts)

+ (NSUInteger)editGeneration {
    return editGeneration;
}

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _pages = NSMapTable.weakToStrongObjectsMapTable;
        // Native commands (address submission, Home, Reload) must remain
        // usable after the user cancels a page-initiated leave request.
        __weak VeinBrowser *owner = browser;
        _monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskKeyDown
            handler:^NSEvent *(NSEvent *event) {
                if (owner && event.window == owner.window && !owner.window.attachedSheet &&
                    (event.type != NSEventTypeKeyDown || !event.isARepeat)) {
                    VeinContexts *contexts = [owner featureOfClass:VeinContexts.class];
                    [contexts page:owner.webView].leaveSpent = NO;
                }
                return event;
            }];
    }
    return self;
}

// Menu tracking and VoiceOver presses need not deliver an event to the
// browser window. Allow another leave prompt, never assume consent.
- (void)willPerformNavigationCommand {
    NSEvent *event = NSApp.currentEvent;
    if (self.busy || (event.type == NSEventTypeKeyDown && event.isARepeat)) return;
    [self page:_browser.webView].leaveSpent = NO;
}

- (VeinPageContext *)page:(WKWebView *)view {
    return [_pages objectForKey:view];
}

- (void)configureWebViewConfiguration:(WKWebViewConfiguration *)configuration {
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    static WKContentWorld *world;
    static WKUserScript *script;
    static VeinScriptHandler *handler;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        world = [WKContentWorld worldWithName:@"Vein.Forms"];
        script = [[WKUserScript alloc] initWithSource:observeForm
            injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:world];
        handler = [[VeinScriptHandler alloc] initWithFeatureClass:VeinContexts.class];
    });
    WKUserContentController *controller = configuration.userContentController;
    [controller addScriptMessageHandler:handler contentWorld:world name:@"veinForm"];
    [controller addUserScript:script];
}

- (void)configureWebView:(WKWebView *)view {
    [_pages setObject:[VeinPageContext new] forKey:view];
    view.UIDelegate = self;
}

- (BOOL)canTransferWebView:(WKWebView *)view {
    // A hidden opener can still owe WebKit a policy decision in this window.
    return !self.busy && !_confirmingClose && ![self page:view].pending;
}

- (void)transferWebView:(WKWebView *)view toFeature:(VeinContexts *)destination {
    VeinMoveRecord(_pages, destination->_pages, view);
    view.UIDelegate = destination;
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    WKWebView *view = message.webView;
    VeinPageContext *page = [self page:view];
    if ([message.body isEqual:@"interaction"]) {
        page.dialogSpent = NO;
        page.leaveSpent = NO;
        [NSNotificationCenter.defaultCenter postNotificationName:VeinUserInteraction object:view];
    }
    if (!message.frameInfo.mainFrame) return;
    if ([message.body isEqual:@"edited"]) {
        editGeneration++;
        page.edited = YES;
        page.approved = NO;
    }
    if ([message.body isEqual:@"clean"]) page.edited = NO;
    page.submitting = [message.body isEqual:@"submit"];
}

- (VeinTabs *)tabs {
    return [_browser featureOfClass:VeinTabs.class];
}

- (BOOL)busy {
    return _closing || _sheet || _browser.window.attachedSheet;
}

- (WKWebView *)webView:(WKWebView *)view createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
    forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    NSURL *url = action.request.URL;
    BOOL blank = !url.absoluteString.length || [url.absoluteString isEqual:@"about:blank"];
    BOOL web = [VeinTrust isWebURL:url];
    if (!vein_context_allow_popup(view == _browser.webView, self.busy, web, blank)) {
        if (!blank && !web) [self requestExternalURL:url fromFrame:action.sourceFrame inWebView:view];
        return nil;
    }

    // Return an unloaded view. WebKit owns the opener relationship, POST
    // body, noopener behavior and the child view's data store.
    WKWebView *child = [self.tabs openWithConfiguration:configuration background:NO];
    VeinPageContext *page = [self page:child];
    page.popup = YES;
    page.opener = view;
    return child;
}

- (void)webViewDidClose:(WKWebView *)view {
    VeinPageContext *page = [self page:view];
    if (!page.popup) return;
    if (view == _browser.webView && page.opener) [self.tabs selectWebView:page.opener];
    [self.tabs closeWebViewWithoutConfirmation:view];
}

- (void)present:(NSAlert *)alert forView:(WKWebView *)view completion:(void (^)(NSModalResponse))completion {
    if (self.busy) {
        completion(NSModalResponseCancel);
        return;
    }
    _sheet = alert;
    _owner = view;
    [alert beginSheetModalForWindow:_browser.window completionHandler:^(NSModalResponse response) {
        if (self->_sheet == alert) {
            self->_sheet = nil;
            self->_owner = nil;
            completion(response);
        } else {
            completion(NSModalResponseCancel);
        }
    }];
}

- (void)cancelSheet {
    if (!_sheet) return;
    NSWindow *window = _sheet.window;
    _sheet = nil;
    _owner = nil;
    [window.sheetParent endSheet:window returnCode:NSModalResponseCancel];
}

- (void)willHideWebView:(WKWebView *)view {
    if (_owner == view) [self cancelSheet];
}

- (void)willCloseWebView:(WKWebView *)view {
    [self willHideWebView:view];
    view.UIDelegate = nil;
    [self cancelPending:[self page:view]];
    [_pages removeObjectForKey:view];
}

- (void)windowWillClose {
    _closing = YES;
    if (_monitor) [NSEvent removeMonitor:_monitor];
    _monitor = nil;
    [self cancelSheet];
}

- (BOOL)canPrompt:(WKWebView *)view {
    return vein_context_allow_prompt(view == _browser.webView, self.busy, [self page:view].dialogSpent);
}

- (void)dialogIn:(WKWebView *)view frame:(WKFrameInfo *)frame message:(NSString *)message
       canCancel:(BOOL)canCancel input:(NSTextField *)input completion:(void (^)(BOOL))completion {
    if (![self canPrompt:view]) {
        completion(NO);
        return;
    }
    [self page:view].dialogSpent = YES;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Message from %@", webOrigin(frame) ?: @"this page"];
    // Bound the content so page text cannot push the buttons off-screen.
    NSString *excerpt = [message substringToIndex:MIN(message.length, 512)];
    alert.informativeText = [[excerpt componentsSeparatedByCharactersInSet:
        NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
    [alert addButtonWithTitle:@"OK"];
    if (canCancel) [alert addButtonWithTitle:@"Cancel"];
    NSButton *close = [alert addButtonWithTitle:@"Close Tab"];
    close.keyEquivalent = @"w";
    close.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    if (input) {
        alert.accessoryView = input;
        alert.window.initialFirstResponder = input;
    }
    [self present:alert forView:view completion:^(NSModalResponse response) {
        completion(response == NSAlertFirstButtonReturn);
        if (response == NSAlertFirstButtonReturn + (canCancel ? 2 : 1)) {
            // AppKit still has the alert attached during its completion.
            // Let it detach before presenting the unsaved-form sheet.
            dispatch_async(dispatch_get_main_queue(), ^{ [self.tabs closeWebView:view]; });
        }
    }];
}

- (void)webView:(WKWebView *)view runJavaScriptAlertPanelWithMessage:(NSString *)message
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))completion {
    [self dialogIn:view frame:frame message:message canCancel:NO input:nil completion:^(__unused BOOL ok) {
        completion();
    }];
}

- (void)webView:(WKWebView *)view runJavaScriptConfirmPanelWithMessage:(NSString *)message
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completion {
    [self dialogIn:view frame:frame message:message canCancel:YES input:nil completion:completion];
}

- (void)webView:(WKWebView *)view runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt
    defaultText:(NSString *)text initiatedByFrame:(WKFrameInfo *)frame
    completionHandler:(void (^)(NSString *))completion {
    NSTextField *input = [[VeinTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    input.stringValue = text ?: @"";
    [self dialogIn:view frame:frame message:prompt canCancel:YES input:input completion:^(BOOL ok) {
        completion(ok ? input.stringValue : nil);
    }];
}

- (NSWorkspace *)workspace {
    return NSWorkspace.sharedWorkspace;
}

- (void)requestExternalURL:(NSURL *)url fromFrame:(WKFrameInfo *)frame inWebView:(WKWebView *)view {
    // A redirect's sourceFrame still identifies the original initiator,
    // not the server issuing the redirect. Do not attribute it to that site.
    if ([self page:view].provisional) return;
    NSString *site = webOrigin(frame);
    NSString *scheme = url.scheme.lowercaseString;
    if (!vein_context_external(scheme.UTF8String, scheme.length, site != nil) ||
        ![self canPrompt:view] || ![self.workspace URLForApplicationToOpenURL:url]) return;

    [self page:view].dialogSpent = YES;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Open a %@ link in another app?", scheme];
    NSString *recipient = [[url.absoluteString componentsSeparatedByString:@"?"] firstObject];
    if (recipient.length > 120) recipient = [[recipient substringToIndex:120] stringByAppendingString:@"…"];
    alert.informativeText = [NSString stringWithFormat:@"%@ wants to open this link outside Vein.\n%@", site, recipient];
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Open"];
    [self present:alert forView:view completion:^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn && self->_browser.webView == view) {
            [self.workspace openURL:url];
        }
    }];
}

- (void)confirmLeaving:(WKWebView *)view action:(NSString *)action completion:(LeaveCompletion)completion {
    NSAlert *alert = [NSAlert new];
    BOOL navigating = [action isEqual:@"Leave"];
    alert.messageText = navigating ? @"Leave this page?" : [action stringByAppendingString:@"?"];
    alert.informativeText = [action isEqual:@"Quit Vein"]
        ? @"Changes you made to forms in any window may not be saved."
        : @"Changes you made to a form may not be saved.";
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:action];
    if (navigating) {
        NSButton *close = [alert addButtonWithTitle:@"Close Tab"];
        close.keyEquivalent = @"w";
        close.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    }
    // A download may receive its headers during a Close Window or Quit
    // decision. Keep the save picker behind that decision.
    VeinTransfers *transfers = !view && !self.busy ? [_browser featureOfClass:VeinTransfers.class] : nil;
    transfers.confirmingClose = YES;
    [self present:alert forView:view completion:^(NSModalResponse response) {
        completion(response == NSAlertSecondButtonReturn);
        transfers.confirmingClose = NO;
        if (view && response == NSAlertThirdButtonReturn) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self.tabs closeWebViewWithoutConfirmation:view];
            });
        }
    }];
}

static BOOL isFragmentLink(WKWebView *view, WKNavigationAction *action) {
    NSURL *current = view.backForwardList.currentItem.URL;
    if (!current || !action.request.URL.fragment || ![action.request.HTTPMethod isEqual:@"GET"] ||
        action.navigationType == WKNavigationTypeReload ||
        action.navigationType == WKNavigationTypeFormSubmitted ||
        action.navigationType == WKNavigationTypeFormResubmitted) return NO;
    NSURLComponents *source = [NSURLComponents componentsWithURL:current resolvingAgainstBaseURL:YES];
    NSURLComponents *target = [NSURLComponents componentsWithURL:action.request.URL resolvingAgainstBaseURL:YES];
    source.fragment = nil;
    target.fragment = nil;
    return [source.URL isEqual:target.URL];
}

- (void)cancelPending:(VeinPageContext *)page {
    LeaveCompletion pending = page.pending;
    page.pending = nil;
    if (pending) pending(NO);
}

- (void)didShowWebView:(WKWebView *)view {
    VeinPageContext *page = [self page:view];
    LeaveCompletion pending = page.pending;
    if (!pending) return;
    page.pending = nil;
    page.leaveSpent = YES;
    [self confirmLeaving:view action:@"Leave" completion:^(BOOL allow) {
        page.approved = allow;
        pending(allow);
    }];
}

- (void)webView:(WKWebView *)view confirmNavigation:(WKNavigationAction *)action
     completion:(LeaveCompletion)completion {
    VeinPageContext *page = [self page:view];
    [self cancelPending:page];
    BOOL submitting = page.submitting && action.navigationType == WKNavigationTypeFormSubmitted;
    page.submitting = NO;
    // WebKit consults policy again before reporting each server redirect.
    // Reuse consent only during the provisional load that followed it.
    BOOL approved = page.approved && page.provisional && view.loading;
    // Back/Forward can move currentItem before commit and leave it at a
    // failed destination, even across a Reload of the retained page.
    if (action.navigationType == WKNavigationTypeBackForward) page.historyUncertain = YES;
    BOOL fragment = page.edited && !page.historyUncertain && isFragmentLink(view, action);
    switch (vein_context_leave(page.edited, submitting, fragment,
                               approved, page.leaveSpent, view == _browser.webView)) {
        case LeaveAllow:
            page.approved = approved || submitting;
            completion(YES);
            break;
        case LeaveDeny:
            completion(NO);
            break;
        case LeaveWait:
            // A sign-in popup can navigate its edited opener before closing.
            // Keep one decision without moving focus away from the popup.
            page.pending = completion;
            break;
        case LeaveAsk:
            page.pending = completion;
            [self didShowWebView:view];
            break;
    }
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    [self page:view].provisional = navigation;
}

- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    VeinPageContext *page = [self page:view];
    if (page.provisional != navigation) return;
    page.provisional = nil;
    page.approved = NO;
}

- (void)webView:(WKWebView *)view navigationResponse:(WKNavigationResponse *)response
    didBecomeDownload:(WKDownload *)download {
    if (response.isForMainFrame) {
        [self page:view].provisional = nil;
        [self page:view].approved = NO;
    }
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    [self resetDocument:view];
}

- (void)resetDocument:(WKWebView *)view {
    [self willHideWebView:view];
    VeinPageContext *page = [self page:view];
    [self cancelPending:page];
    page.provisional = nil;
    page.approved = NO;
    page.edited = NO;
    // Do not treat a link to the stale entry as a same-page fragment.
    VeinTrust *trust = [_browser featureOfClass:VeinTrust.class];
    NSURL *committed = [trust committedURLForWebView:view];
    page.historyUncertain = committed && ![committed isEqual:view.backForwardList.currentItem.URL];
    page.submitting = NO;
    page.leaveSpent = NO;
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [self resetDocument:view];
    [self page:view].dialogSpent = NO;
}

- (void)confirmCloseWebView:(WKWebView *)view completion:(LeaveCompletion)completion {
    VeinPageContext *page = [self page:view];
    if (!page.edited) {
        completion(YES);
        return;
    }
    [self cancelPending:page];
    [self.tabs selectWebView:view];
    [self confirmLeaving:view action:@"Close Tab" completion:^(BOOL allow) {
        // Selecting the next tab can immediately present its pending leave
        // prompt. Let AppKit detach this sheet before changing selection.
        dispatch_async(dispatch_get_main_queue(), ^{ completion(allow); });
    }];
}

- (BOOL)hasEdits {
    for (VeinPageContext *page in _pages.objectEnumerator) {
        if (page.edited) return YES;
    }
    return NO;
}

- (BOOL)windowShouldClose {
    if (_confirmingClose) return NO;
    if (_closing || !self.hasEdits) return YES;
    _confirmingClose = YES;
    [self confirmLeaving:nil action:@"Close Window" completion:^(BOOL allow) {
        if (!allow) {
            self->_confirmingClose = NO;
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_confirmingClose = NO;
            if (self->_closing) return;
            self->_closing = YES;
            [self->_browser.window performClose:nil];
            self->_closing = NO;
        });
    }];
    return NO;
}

- (NSApplicationTerminateReply)confirmQuit:(void (^)(BOOL))reply {
    // Check every window before presenting one app-wide decision. Otherwise
    // a frontmost edit can mask another window's pending confirmation.
    VeinContexts *owner = nil;
    for (VeinBrowser *browser in VeinBrowser.openBrowsers) {
        VeinContexts *contexts = [browser featureOfClass:VeinContexts.class];
        if (!contexts) continue;
        if (contexts->_confirmingClose) return NSTerminateCancel;
        if (!contexts.hasEdits) continue;
        if (contexts.busy) return NSTerminateCancel;
        if (!owner) owner = contexts;
    }
    if (!owner) return NSTerminateNow;
    [owner->_browser.window makeKeyAndOrderFront:nil];
    [owner confirmLeaving:nil action:@"Quit Vein" completion:reply];
    return NSTerminateLater;
}

- (id<WKUIDelegate>)handlerFor:(SEL)selector {
    for (id feature in _browser.features) {
        if (feature != self && [feature respondsToSelector:selector]) return feature;
    }
    return nil;
}

- (void)webView:(WKWebView *)view runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> *))completion {
    id<WKUIDelegate> handler = [self handlerFor:_cmd];
    if (handler) [handler webView:view runOpenPanelWithParameters:parameters initiatedByFrame:frame completionHandler:completion];
    else completion(nil);
}

- (void)webView:(WKWebView *)view requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
    initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type decisionHandler:(void (^)(WKPermissionDecision))decision {
    id<WKUIDelegate> handler = [self handlerFor:_cmd];
    if (handler) [handler webView:view requestMediaCapturePermissionForOrigin:origin initiatedByFrame:frame type:type decisionHandler:decision];
    else decision(WKPermissionDecisionDeny);
}

- (void)webView:(WKWebView *)view requestGeolocationPermissionForOrigin:(WKSecurityOrigin *)origin
    initiatedByFrame:(WKFrameInfo *)frame decisionHandler:(void (^)(WKPermissionDecision))decision {
    decision(WKPermissionDecisionDeny);
}

@end
