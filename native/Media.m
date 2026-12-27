#import "Tabs.h"
#import "Trust.h"

extern uint8_t vein_media_audio(bool muted, bool audible, bool toggle);
extern uint8_t vein_media_presentation(bool presenting, bool selected, bool webSite, bool dismiss);

enum { Quiet, Playing, Muted };
enum { Normal, ShowExit, RequestExit };

static WKContentWorld *mediaWorld(void) {
    return [WKContentWorld worldWithName:@"org.gordysc.vein.media"];
}

@interface VeinMediaTab : NSObject
@property(nonatomic, weak) WKWebView *view;
@property(nonatomic) NSButton *speaker;
@property(nonatomic) NSMutableDictionary<NSString *, WKFrameInfo *> *frames;
@property(nonatomic) NSMutableSet<NSString *> *audible;
@property(nonatomic) BOOL muted;
@end

@implementation VeinMediaTab
- (instancetype)initWithView:(WKWebView *)view {
    if ((self = [super init])) {
        _view = view;
        _frames = [NSMutableDictionary dictionary];
        _audible = [NSMutableSet set];
        _speaker = [NSButton buttonWithTitle:@"" target:self action:@selector(toggle:)];
        _speaker.bordered = NO;
        _speaker.imagePosition = NSImageOnly;
        _speaker.hidden = YES;
        [_speaker.widthAnchor constraintEqualToConstant:22].active = YES;
    }
    return self;
}

- (void)updateSpeaker:(BOOL)toggle {
    uint8_t state = vein_media_audio(_muted, _audible.count > 0, toggle);
    _muted = state == Muted;
    _speaker.hidden = state == Quiet;
    NSString *label = _muted ? @"Unmute Tab" : @"Mute Tab";
    NSString *symbol = _muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill";
    _speaker.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
    _speaker.toolTip = label;
    _speaker.accessibilityLabel = label;
}

- (void)toggle:(id)sender {
    [self updateSpeaker:YES];
    for (WKFrameInfo *frame in _frames.allValues) {
        [_view callAsyncJavaScript:@"veinSetMuted(muted)" arguments:@{@"muted": @(_muted)}
                           inFrame:frame inContentWorld:mediaWorld() completionHandler:nil];
    }
}

- (void)clearFrames {
    [_frames removeAllObjects];
    [_audible removeAllObjects];
    [self updateSpeaker:NO];
}
@end

@interface VeinMedia : NSObject <VeinNavigationObserver, WKScriptMessageHandlerWithReply>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, VeinMediaTab *> *tabs;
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
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tabsChanged:)
            name:VeinTabsDidChangeNotification object:nil];
    }
    return self;
}

- (void)configureWebViewConfiguration:(WKWebViewConfiguration *)configuration {
    configuration.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
    configuration.preferences.elementFullscreenEnabled = YES;
    static NSString *source;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"Media" withExtension:@"js"];
        if (url) source = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    });
    if (!source) return;
    WKUserContentController *controller = configuration.userContentController;
    [controller addScriptMessageHandlerWithReply:self contentWorld:mediaWorld() name:@"veinMedia"];
    [controller addUserScript:[[WKUserScript alloc] initWithSource:source
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:mediaWorld()]];
}

- (void)configureWebView:(WKWebView *)view {
    [_tabs setObject:[[VeinMediaTab alloc] initWithView:view] forKey:view];
    [view addObserver:self forKeyPath:@"fullscreenState" options:0 context:NULL];
    [view addObserver:self forKeyPath:@"URL" options:0 context:NULL];
}

- (void)tabsChanged:(NSNotification *)notification {
    VeinTabs *tabs = notification.object;
    if (tabs != [_browser featureOfClass:VeinTabs.class]) return;
    for (WKWebView *view in tabs.webViews) {
        NSButton *button = [_tabs objectForKey:view].speaker;
        NSStackView *strip = [tabs accessoriesForWebView:view];
        if (button && ![strip.arrangedSubviews containsObject:button]) [strip addArrangedSubview:button];
    }
}

- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message
                 replyHandler:(void (^)(id, NSString *))reply {
    VeinMediaTab *tab = [_tabs objectForKey:message.webView];
    NSArray *body = message.body;
    NSString *frame = body.firstObject;
    if (body.lastObject == NSNull.null) {
        [tab.frames removeObjectForKey:frame];
    } else {
        tab.frames[frame] = message.frameInfo;
    }
    if ([body.lastObject isEqual:@YES]) [tab.audible addObject:frame];
    else [tab.audible removeObject:frame];
    [tab updateSpeaker:NO];
    reply(@(tab.muted), nil);
}

- (void)removeExitButton {
    [_exitButton removeFromSuperview];
    _exitButton = nil;
    _presenter = nil;
    if (_escapeMonitor) [NSEvent removeMonitor:_escapeMonitor];
    _escapeMonitor = nil;
}

- (void)exitFullScreen:(id)sender {
    [self updatePresentation:_browser.webView dismiss:YES];
}

- (void)updatePresentation:(WKWebView *)view dismiss:(BOOL)dismiss {
    VeinTrust *trust = [_browser featureOfClass:VeinTrust.class];
    NSURL *site = [trust committedURLForWebView:view];
    BOOL presenting = view.fullscreenState == WKFullscreenStateEnteringFullscreen ||
                      view.fullscreenState == WKFullscreenStateInFullscreen;
    uint8_t action = vein_media_presentation(presenting, view == _browser.webView, site.host.length > 0, dismiss);
    if (action == Normal) {
        if (_presenter == view) [self removeExitButton];
        return;
    }
    if (action == RequestExit) {
        // Let WebKit finish returning the live view to its original container.
        // Closing all presentations here can leave the page detached on macOS.
        [view callAsyncJavaScript:@"if (document.fullscreenElement) await document.exitFullscreen()"
                       arguments:@{} inFrame:nil inContentWorld:mediaWorld() completionHandler:nil];
        return;
    }
    if (action != ShowExit || _exitButton || view.fullscreenState != WKFullscreenStateInFullscreen) return;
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
    BOOL navigating = [keyPath isEqualToString:@"URL"];
    [self updatePresentation:view dismiss:navigating];
    // WebKit may reinsert its view after the browser switched tabs.
    if (!navigating && view.fullscreenState == WKFullscreenStateNotInFullscreen &&
        view != _browser.webView && view.window == _browser.window) {
        [view removeFromSuperview];
    }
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
    [view removeObserver:self forKeyPath:@"URL"];
    [view removeObserver:self forKeyPath:@"fullscreenState"];
    if (_presenter == view) [self removeExitButton];
    [view setAllMediaPlaybackSuspended:YES completionHandler:nil];
    [view closeAllMediaPresentationsWithCompletionHandler:nil];
    [_tabs removeObjectForKey:view];
}
@end
