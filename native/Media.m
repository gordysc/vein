#import "Tabs.h"
#import "Editing.h"
#import "Trust.h"
#import <objc/runtime.h>

static char ClosingObserver;

extern uint8_t vein_media_audio(bool muted, bool audible, bool toggle);
extern uint8_t vein_media_presentation(bool presenting, bool selected, bool webSite, bool dismiss);

enum { Quiet, Playing, Muted };
enum { Normal, ShowExit, RequestExit };

static WKContentWorld *mediaWorld(void) {
    return [WKContentWorld worldWithName:@"org.gordysc.vein.media"];
}

typedef void (^MediaReply)(id, NSString *);

@interface VeinMediaTab : NSObject
@property(nonatomic, weak) NSView *container;
@property(nonatomic, weak) NSWindow *presentation;
@property(nonatomic) NSTimer *exitTimer;
@property(nonatomic) NSButton *speaker;
@property(nonatomic) NSMutableDictionary<NSString *, MediaReply> *replies;
@property(nonatomic) NSMutableSet<NSString *> *audible;
@property(nonatomic) BOOL muted;
@end

@implementation VeinMediaTab
- (instancetype)init {
    if ((self = [super init])) {
        _replies = [NSMutableDictionary dictionary];
        _audible = [NSMutableSet set];
    }
    return self;
}

- (NSButton *)ensureSpeaker {
    if (!_speaker) {
        _speaker = [NSButton buttonWithTitle:@"" target:self action:@selector(toggle:)];
        _speaker.bordered = NO;
        _speaker.imagePosition = NSImageOnly;
        _speaker.hidden = YES;
        [_speaker.widthAnchor constraintEqualToConstant:22].active = YES;
    }
    return _speaker;
}

- (void)updateSpeaker:(BOOL)toggle {
    uint8_t state = vein_media_audio(_muted, _audible.count > 0, toggle);
    _muted = state == Muted;
    if (state == Quiet && !_speaker) return;
    NSButton *speaker = [self ensureSpeaker];
    speaker.hidden = state == Quiet;
    static NSImage *muteImage, *unmuteImage;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        muteImage = [NSImage imageWithSystemSymbolName:@"speaker.wave.2.fill" accessibilityDescription:@"Mute Tab"];
        unmuteImage = [NSImage imageWithSystemSymbolName:@"speaker.slash.fill" accessibilityDescription:@"Unmute Tab"];
    });
    NSString *label = _muted ? @"Unmute Tab" : @"Mute Tab";
    speaker.image = _muted ? unmuteImage : muteImage;
    speaker.toolTip = label;
    speaker.accessibilityLabel = label;
}

- (void)finishReplies:(id)value {
    NSArray *pending = _replies.allValues;
    [_replies removeAllObjects];
    for (MediaReply reply in pending) reply(value, nil);
}

- (void)toggle:(id)sender {
    [self updateSpeaker:YES];
    [self finishReplies:@(_muted)];
}

- (void)clearFrames {
    [self finishReplies:nil];
    [_audible removeAllObjects];
    [self updateSpeaker:NO];
}
@end

@interface VeinMedia : NSObject <VeinNavigationObserver, WKScriptMessageHandlerWithReply>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, VeinMediaTab *> *tabs;
@property(nonatomic) NSHashTable<WKWebView *> *pendingSpeakers;
@property(nonatomic, weak) WKWebView *presenter;
@property(nonatomic) NSButton *exitButton;
@property(nonatomic) id escapeMonitor;
@end

@implementation VeinMedia
VEIN_FEATURE(VeinMedia)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _tabs = [NSMapTable weakToStrongObjectsMapTable];
        _pendingSpeakers = [NSHashTable weakObjectsHashTable];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tabsChanged:)
            name:VeinTabsDidChangeNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(willBeginSheet:)
            name:NSWindowWillBeginSheetNotification object:browser.window];
    }
    return self;
}

- (void)windowWillClose {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self removeExitButton];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)configureWebViewConfiguration:(WKWebViewConfiguration *)configuration {
    configuration.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
    configuration.preferences.elementFullscreenEnabled = YES;
    static WKContentWorld *world;
    static WKUserScript *script;
    static VeinScriptHandler *handler;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"Media" withExtension:@"js"];
        NSString *source = url ? [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil] : nil;
        if (!source) return;
        world = mediaWorld();
        script = [[WKUserScript alloc] initWithSource:source
            injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:world];
        handler = [[VeinScriptHandler alloc] initWithFeatureClass:VeinMedia.class];
    });
    if (!script) return;
    WKUserContentController *controller = configuration.userContentController;
    [controller addScriptMessageHandlerWithReply:handler contentWorld:world name:@"veinMedia"];
    [controller addUserScript:script];
}

- (void)configureWebView:(WKWebView *)view {
    [_tabs setObject:[VeinMediaTab new] forKey:view];
    [view addObserver:self forKeyPath:@"fullscreenState" options:0 context:NULL];
}

- (void)transferWebView:(WKWebView *)view toFeature:(VeinMedia *)destination {
    [view removeObserver:self forKeyPath:@"fullscreenState"];
    VeinMoveRecord(_tabs, destination.tabs, view);
    if ([_pendingSpeakers containsObject:view]) {
        [_pendingSpeakers removeObject:view];
        [destination.pendingSpeakers addObject:view];
    }
    [view addObserver:destination forKeyPath:@"fullscreenState" options:0 context:NULL];
}

- (void)didShowWebView:(WKWebView *)view {
    [_tabs objectForKey:view].container = view.superview;
}

- (void)attachSpeakerForView:(WKWebView *)view tab:(VeinMediaTab *)tab {
    NSButton *button = tab.speaker;
    if (!button) return;
    VeinTabs *tabs = [_browser featureOfClass:VeinTabs.class];
    NSStackView *strip = [tabs accessoriesForWebView:view];
    if (strip) {
        if (button.superview != strip) [strip addArrangedSubview:button];
        [_pendingSpeakers removeObject:view];
    } else {
        [_pendingSpeakers addObject:view];
    }
}

- (void)tabsChanged:(NSNotification *)notification {
    if (!_pendingSpeakers.count) return;
    VeinTabs *tabs = notification.object;
    if (tabs != [_browser featureOfClass:VeinTabs.class]) return;
    for (WKWebView *view in _pendingSpeakers.allObjects) {
        VeinMediaTab *tab = [_tabs objectForKey:view];
        if (!tab.speaker) {
            [_pendingSpeakers removeObject:view];
            continue;
        }
        NSStackView *strip = [tabs accessoriesForWebView:view];
        if (strip) {
            if (tab.speaker.superview != strip) [strip addArrangedSubview:tab.speaker];
            [_pendingSpeakers removeObject:view];
        }
    }
}

- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message
                 replyHandler:(void (^)(id, NSString *))reply {
    VeinMediaTab *tab = [_tabs objectForKey:message.webView];
    NSArray *body = message.body;
    NSString *frame = body.firstObject;
    id playing = body[1];
    MediaReply previous = tab.replies[frame];
    if (previous) previous(nil, nil);
    [tab.replies removeObjectForKey:frame];
    if ([playing isEqual:@YES]) [tab.audible addObject:frame];
    else [tab.audible removeObject:frame];
    [tab updateSpeaker:NO];
    if (tab.speaker) [self attachSpeakerForView:message.webView tab:tab];

    if (!tab || playing == NSNull.null) reply(nil, nil);
    else if (tab.muted != [body[2] boolValue]) reply(@(tab.muted), nil);
    else tab.replies[frame] = [reply copy];
}

- (void)removeExitButton {
    [_exitButton removeFromSuperview];
    _exitButton = nil;
    _presenter = nil;
    if (_escapeMonitor) [NSEvent removeMonitor:_escapeMonitor];
    _escapeMonitor = nil;
}

- (void)exitFullScreen:(id)sender {
    if (_presenter) [self updatePresentation:_presenter dismiss:YES];
}

- (void)willBeginSheet:(NSNotification *)notification {
    // The browser can ask to leave an edited page before navigation starts.
    [self updatePresentation:_browser.webView dismiss:YES];
}

- (void)updatePresentation:(WKWebView *)view dismiss:(BOOL)dismiss {
    VeinMediaTab *tab = [_tabs objectForKey:view];
    if (!tab) return;
    if (view.window && view.window != _browser.window) tab.presentation = view.window;
    VeinTrust *trust = [_browser featureOfClass:VeinTrust.class];
    NSURL *site = [trust committedURLForWebView:view];
    BOOL presenting = view.fullscreenState == WKFullscreenStateEnteringFullscreen ||
                      view.fullscreenState == WKFullscreenStateInFullscreen;
    BOOL exiting = dismiss || tab.exitTimer || _browser.window.attachedSheet;
    uint8_t action = vein_media_presentation(presenting, view == _browser.webView,
                                              site.host.length > 0, exiting);
    if (action == Normal) {
        if (_presenter == view) [self removeExitButton];
        if (view.fullscreenState == WKFullscreenStateNotInFullscreen) {
            [tab.exitTimer invalidate];
            tab.exitTimer = nil;
            tab.presentation = nil;
        }
        return;
    }
    if (action == RequestExit) {
        // Use the presentation window's native Escape action. This works
        // without evaluating script or granting the page user activation.
        if (!tab.exitTimer) {
            // A blocked content process may never respond to the normal exit.
            __weak WKWebView *weakView = view;
            __weak typeof(self) weakSelf = self;
            tab.exitTimer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:NO block:^(__unused NSTimer *timer) {
                WKWebView *blocked = weakView;
                VeinMedia *media = weakSelf;
                if (!blocked || !media) return;
                // The tab may already be detached or reselected. Use the
                // presentation window captured before switching views.
                NSWindow *presentation = [media.tabs objectForKey:blocked].presentation;
                if (media.presenter == blocked) [media removeExitButton];
                [blocked closeAllMediaPresentationsWithCompletionHandler:nil];
                if (presentation.visible) {
                    [presentation orderOut:nil];
                    if (media.browser.webView == blocked) [media.browser.window orderFront:nil];
                }
            }];
        }
        if (view.fullscreenState == WKFullscreenStateInFullscreen && view.window != _browser.window) {
            [view.window cancelOperation:self];
        }
        return;
    }
    if (action != ShowExit || _presenter == view || view.fullscreenState != WKFullscreenStateInFullscreen) return;
    if (_exitButton) [self removeExitButton];
    _presenter = view;

    // WebKit moves the view to a separate window. Put the exit control
    // above the web view so system image-analysis overlays can't eat clicks.
    NSView *host = view.window.contentView;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:site resolvingAgainstBaseURL:NO];
    NSString *port = site.port ? [NSString stringWithFormat:@":%@", site.port] : @"";
    NSString *title = [NSString stringWithFormat:@"Exit Full Screen (Esc)  ·  %@://%@%@",
                       site.scheme, parts.encodedHost, port];
    _exitButton = [NSButton buttonWithTitle:title target:self action:@selector(exitFullScreen:)];
    _exitButton.translatesAutoresizingMaskIntoConstraints = NO;
    _exitButton.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [host addSubview:_exitButton positioned:NSWindowAbove relativeTo:nil];
    [NSLayoutConstraint activateConstraints:@[
        [_exitButton.topAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.topAnchor constant:12],
        [_exitButton.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
        [_exitButton.widthAnchor constraintLessThanOrEqualToAnchor:host.widthAnchor constant:-24]
    ]];
    __weak typeof(self) weakSelf = self;
    _escapeMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        if (event.keyCode != 53 || event.window != weakSelf.exitButton.window) return event;
        [weakSelf exitFullScreen:nil];
        return nil;
    }];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(WKWebView *)view
                        change:(NSDictionary *)change context:(void *)context {
    if ([_tabs objectForKey:view]) {
        [self updatePresentation:view dismiss:NO];
    } else {
        // A closing tab can finish entering or exiting after teardown.
        if (view.fullscreenState != WKFullscreenStateNotInFullscreen) {
            if (view.window != _browser.window) [view.window orderOut:nil];
            return;
        }
        [view removeObserver:self forKeyPath:@"fullscreenState"];
    }
    if (view.fullscreenState != WKFullscreenStateNotInFullscreen) return;
    // WebKit can complete a forced exit without restoring its placeholder,
    // or restore an old view after the user has already switched tabs.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (view.fullscreenState != WKFullscreenStateNotInFullscreen) return;
        VeinBrowser *owner = ((VeinWebView *)view).browser;
        if (owner && owner != self.browser) return;
        NSView *container = [self.tabs objectForKey:view].container;
        if (!container || view != self.browser.webView) {
            [view removeFromSuperview];
        } else if (view.superview != container) {
            view.frame = container.bounds;
            [container addSubview:view positioned:NSWindowBelow relativeTo:nil];
        }
    });
    // The dispatched cleanup now retains us through the last callback.
    objc_setAssociatedObject(view, &ClosingObserver, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    [self updatePresentation:view dismiss:YES];
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    [[_tabs objectForKey:view] clearFrames];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [[_tabs objectForKey:view] clearFrames];
    [self updatePresentation:view dismiss:YES];
}

- (void)willHideWebView:(WKWebView *)view {
    [self updatePresentation:view dismiss:YES];
}

- (void)willCloseWebView:(WKWebView *)view {
    VeinMediaTab *tab = [_tabs objectForKey:view];
    [tab.exitTimer invalidate];
    [tab clearFrames];
    if (_presenter == view) [self removeExitButton];
    [_pendingSpeakers removeObject:view];
    [_tabs removeObjectForKey:view];
    // Keep observing an outstanding transition to remove any restored view.
    if (view.fullscreenState == WKFullscreenStateNotInFullscreen) {
        [view removeObserver:self forKeyPath:@"fullscreenState"];
    } else {
        // A window can go away before WebKit finishes exiting. Keep the
        // observer alive with this view until the last state notification.
        objc_setAssociatedObject(view, &ClosingObserver, self, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [tab.presentation orderOut:nil];
    }
    [view setAllMediaPlaybackSuspended:YES completionHandler:nil];
    [view closeAllMediaPresentationsWithCompletionHandler:nil];
}
@end
