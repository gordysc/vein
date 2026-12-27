#import "Contexts.h"
#import "Tabs.h"
#import "Trust.h"

extern bool vein_context_allow_popup(bool active, bool busy, bool web, bool blank);
extern bool vein_context_allow_prompt(bool active, bool busy, bool spent);
extern bool vein_context_external(const char *scheme, size_t length, bool webOrigin);
extern bool vein_context_confirm_leave(bool edited, bool submitting, bool fragment);

// WKUIDelegate has no public beforeunload callback. Observe trusted edits
// in an isolated world. Never collect field names, values or keystrokes.
static NSString *const observeForm =
    @"(() => {"
    "  const send = state => window.webkit.messageHandlers.veinForm.postMessage(state);"
    "  const edited = new Set();"
    "  addEventListener('input', event => {"
    "    const field = event.target;"
    "    if (!event.isTrusted || !field.matches('input, textarea, select')) return;"
    "    if (!edited.size) send('edited');"
    "    edited.add(field.form || field);"
    "  }, true);"
    "  addEventListener('reset', event => {"
    "    setTimeout(() => {"
    "      if (!event.defaultPrevented && edited.delete(event.target) && !edited.size) send('clean');"
    "    });"
    "  }, true);"
    "  addEventListener('pageshow', event => { if (event.persisted && edited.size) send('edited'); });"
    "  for (const type of ['pointerdown', 'keydown'])"
    "    addEventListener(type, event => { if (event.isTrusted && !event.repeat) send('interaction'); }, true);"
    "})();";

static NSString *webOrigin(WKFrameInfo *frame) {
    WKSecurityOrigin *origin = frame.securityOrigin;
    if (!origin.host.length || !([origin.protocol isEqual:@"https"] || [origin.protocol isEqual:@"http"])) {
        return nil;
    }
    NSString *port = origin.port ? [NSString stringWithFormat:@":%ld", (long)origin.port] : @"";
    return [NSString stringWithFormat:@"%@://%@%@", origin.protocol, origin.host, port];
}

@interface VeinContexts () <VeinNavigationObserver, VeinTabClosePolicy, WKScriptMessageHandler>
@end

@implementation VeinContexts {
    __weak VeinBrowser *_browser;
    NSHashTable<WKWebView *> *_popups;
    NSHashTable<WKWebView *> *_edited;
    NSHashTable<WKWebView *> *_spent;
    NSAlert *_sheet;
    __weak WKWebView *_owner;
    BOOL _closing;
}

VEIN_FEATURE(VeinContexts)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _popups = NSHashTable.weakObjectsHashTable;
        _edited = NSHashTable.weakObjectsHashTable;
        _spent = NSHashTable.weakObjectsHashTable;
    }
    return self;
}

- (void)configureWebViewConfiguration:(WKWebViewConfiguration *)configuration {
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    WKContentWorld *world = [WKContentWorld worldWithName:@"Vein.Forms"];
    WKUserContentController *controller = configuration.userContentController;
    [controller addScriptMessageHandler:self contentWorld:world name:@"veinForm"];
    [controller addUserScript:[[WKUserScript alloc] initWithSource:observeForm
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:world]];
}

- (void)configureWebView:(WKWebView *)view {
    view.UIDelegate = self;
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    WKWebView *view = message.webView;
    if (!message.frameInfo.mainFrame || view.UIDelegate != self) return;
    if ([message.body isEqual:@"edited"]) [_edited addObject:view];
    if ([message.body isEqual:@"clean"]) [_edited removeObject:view];
    if ([message.body isEqual:@"interaction"]) [_spent removeObject:view];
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
    if (child) [_popups addObject:child];
    return child;
}

- (void)webViewDidClose:(WKWebView *)view {
    if ([_popups containsObject:view]) [self.tabs closeWebViewWithoutConfirmation:view];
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
    [_edited removeObject:view];
    [_spent removeObject:view];
    [_popups removeObject:view];
}

- (void)windowWillClose {
    _closing = YES;
    [self cancelSheet];
}

- (BOOL)canPrompt:(WKWebView *)view {
    return vein_context_allow_prompt(view == _browser.webView, self.busy, [_spent containsObject:view]);
}

- (void)dialogIn:(WKWebView *)view frame:(WKFrameInfo *)frame message:(NSString *)message
       canCancel:(BOOL)canCancel input:(NSTextField *)input completion:(void (^)(BOOL))completion {
    if (![self canPrompt:view]) {
        completion(NO);
        return;
    }
    [_spent addObject:view];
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
    [self dialogIn:view frame:frame message:message canCancel:NO input:nil completion:^(BOOL ok) {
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
    NSTextField *input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
    input.stringValue = text ?: @"";
    [self dialogIn:view frame:frame message:prompt canCancel:YES input:input completion:^(BOOL ok) {
        completion(ok ? input.stringValue : nil);
    }];
}

- (NSWorkspace *)workspace {
    return NSWorkspace.sharedWorkspace;
}

- (void)requestExternalURL:(NSURL *)url fromFrame:(WKFrameInfo *)frame inWebView:(WKWebView *)view {
    NSString *site = webOrigin(frame);
    NSString *scheme = url.scheme.lowercaseString;
    if (!vein_context_external(scheme.UTF8String, scheme.length, site != nil) ||
        ![self canPrompt:view] || ![self.workspace URLForApplicationToOpenURL:url]) return;

    [_spent addObject:view];
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Open a %@ link in another app?", scheme];
    alert.informativeText = [NSString stringWithFormat:@"%@ wants to open this link outside Vein.", site];
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Open"];
    [self present:alert forView:view completion:^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn && self->_browser.webView == view) {
            [self.workspace openURL:url];
        }
    }];
}

- (void)confirmLeaving:(WKWebView *)view completion:(void (^)(BOOL))completion {
    NSAlert *alert = [NSAlert new];
    alert.messageText = view ? @"Leave this page?" : @"Close this window?";
    alert.informativeText = @"Changes you made to a form may not be saved.";
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:view ? @"Leave" : @"Close Window"];
    [self present:alert forView:view completion:^(NSModalResponse response) {
        completion(response == NSAlertSecondButtonReturn);
    }];
}

static BOOL isFragmentLink(WKWebView *view, WKNavigationAction *action) {
    if (!view.URL || !action.request.URL.fragment || action.navigationType == WKNavigationTypeReload) return NO;
    NSURLComponents *source = [NSURLComponents componentsWithURL:view.URL resolvingAgainstBaseURL:YES];
    NSURLComponents *target = [NSURLComponents componentsWithURL:action.request.URL resolvingAgainstBaseURL:YES];
    source.fragment = nil;
    target.fragment = nil;
    return [source.URL isEqual:target.URL];
}

- (void)webView:(WKWebView *)view confirmNavigation:(WKNavigationAction *)action
     completion:(void (^)(BOOL))completion {
    BOOL edited = [_edited containsObject:view];
    BOOL submitting = action.navigationType == WKNavigationTypeFormSubmitted;
    if (!vein_context_confirm_leave(edited, submitting, edited && isFragmentLink(view, action))) {
        completion(YES);
    } else if (view != _browser.webView) {
        completion(NO);
    } else {
        [self confirmLeaving:view completion:completion];
    }
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    [self willHideWebView:view];
    [_edited removeObject:view];
}

- (void)confirmCloseWebView:(WKWebView *)view completion:(void (^)(BOOL))completion {
    if (![_edited containsObject:view]) {
        completion(YES);
        return;
    }
    [self.tabs selectWebView:view];
    [self confirmLeaving:view completion:completion];
}

- (BOOL)windowShouldClose {
    if (_closing || !_edited.count) return YES;
    [self confirmLeaving:nil completion:^(BOOL allow) {
        if (allow) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_closing = YES;
                [self->_browser.window performClose:nil];
                self->_closing = NO;
            });
        }
    }];
    return NO;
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
