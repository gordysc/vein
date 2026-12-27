#import "Menus.h"
#import "Editing.h"
#import "Trust.h"

int64_t vein_find_position(int64_t total, int64_t moves);
int32_t vein_page_zoom(int32_t percent, int32_t direction);

typedef NS_ENUM(NSUInteger, FindRequest) {
    FindIdle, FindRefresh, FindReveal
};

@interface VeinFind : NSObject <VeinNavigationObserver, NSTextFieldDelegate, NSMenuItemValidation>
@end

static NSString *VeinFindScript(void) {
    static NSString *script;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"Find" withExtension:@"js"];
        if (url) script = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    });
    return script;
}

@implementation VeinFind {
    __weak VeinBrowser *_browser;
    NSStackView *_bar;
    NSTextField *_query;
    NSTextField *_status;
    NSButton *_zoom;
    WKContentWorld *_world;
    __weak WKWebView *_searchedView;
    NSUInteger _generation;
    BOOL _searching;
    FindRequest _pending;
    int64_t _total; // -1 until the initial count, 0 after a miss.
    int64_t _moves;
}
VEIN_FEATURE(VeinFind)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if (!(self = [super init])) return nil;
    _browser = browser;
    _world = [WKContentWorld worldWithName:@"org.gordysc.vein.find"];

    NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    NSMenu *edit = VeinMenu(browser, @"Edit");
    [edit addItem:NSMenuItem.separatorItem];
    VeinAddMenuItem(edit, @"Find…", @"f", cmd, self, @selector(showFind:));
    VeinAddMenuItem(edit, @"Find Next", @"g", cmd, self, @selector(next:));
    VeinAddMenuItem(edit, @"Find Previous", @"G", cmd | NSEventModifierFlagShift, self, @selector(previous:));

    NSMenu *view = VeinMenu(browser, @"View");
    VeinAddMenuItem(view, @"Zoom In", @"+", cmd, self, @selector(zoomIn:));
    NSMenuItem *equals = VeinAddMenuItem(view, @"Zoom In", @"=", cmd, self, @selector(zoomIn:));
    equals.hidden = YES;
    equals.allowsKeyEquivalentWhenHidden = YES;
    VeinAddMenuItem(view, @"Zoom Out", @"-", cmd, self, @selector(zoomOut:));
    VeinAddMenuItem(view, @"Actual Size", @"0", cmd, self, @selector(resetZoom:));

    _zoom = [NSButton buttonWithTitle:@"100%" target:self action:@selector(resetZoom:)];
    _zoom.toolTip = @"Reset page zoom";
    [browser.trailingControls addArrangedSubview:_zoom];

    _query = [VeinTextField textFieldWithString:@""];
    _query.placeholderString = @"Find on Page";
    _query.accessibilityLabel = @"Find on Page";
    _query.usesSingleLineMode = YES;
    _query.lineBreakMode = NSLineBreakByClipping;
    _query.delegate = self;
    [_query setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_query setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _status = [NSTextField labelWithString:@""];
    _status.accessibilityLabel = @"Find results";
    NSButton *previous = [NSButton buttonWithTitle:@"Previous" target:self action:@selector(previous:)];
    NSButton *next = [NSButton buttonWithTitle:@"Next" target:self action:@selector(next:)];
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(done:)];
    done.keyEquivalent = @"\e";
    _bar = [NSStackView stackViewWithViews:@[_query, _status, previous, next, done]];
    _bar.edgeInsets = NSEdgeInsetsMake(4, 8, 4, 8);
    return self;
}

- (int32_t)percent {
    return (int32_t)lround(_browser.webView.pageZoom * 100);
}

- (void)updateZoom {
    _zoom.title = [NSString stringWithFormat:@"%d%%", self.percent];
    _zoom.accessibilityLabel = [NSString stringWithFormat:@"Page zoom %@, reset to actual size", _zoom.title];
}

- (void)didShowWebView:(WKWebView *)view { [self updateZoom]; }

- (void)zoomBy:(int32_t)direction {
    WKWebView *view = _browser.webView;
    view.pageZoom = vein_page_zoom(self.percent, direction) / 100.0;
    [self updateZoom];
}

- (void)zoomIn:(id)sender { [self zoomBy:1]; }
- (void)zoomOut:(id)sender { [self zoomBy:-1]; }
- (void)resetZoom:(id)sender { [self zoomBy:0]; }

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    NSWindow *window = _browser.window;
    NSWindow *key = NSApp.keyWindow;
    if (!_browser.webView || _browser.webView.hidden || window.attachedSheet ||
        window.miniaturized || (key && key != window)) return NO;
    if (item.action == @selector(zoomIn:)) return self.percent < vein_page_zoom(self.percent, 1);
    if (item.action == @selector(zoomOut:)) return self.percent > vein_page_zoom(self.percent, -1);
    if (item.action == @selector(next:) || item.action == @selector(previous:)) return _query.stringValue.length > 0;
    return YES;
}

- (void)showFind:(id)sender {
    if (_browser.webView.hidden) return;
    if (!_searchedView) {
        _searchedView = _browser.webView;
        [_searchedView addObserver:self forKeyPath:@"URL" options:NSKeyValueObservingOptionOld context:NULL];
        [_searchedView addObserver:self forKeyPath:@"hidden" options:0 context:NULL];
        [_browser.topRows addArrangedSubview:_bar];
        [_bar.widthAnchor constraintEqualToAnchor:_browser.topRows.widthAnchor].active = YES;
    }
    [_query selectText:nil];
}

// A route can replace the text, or simply track our own scroll. Refresh
// without changing focus or scrolling again. Loads close Find separately.
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                       change:(NSDictionary *)change context:(void *)context {
    if (object == _searchedView && [keyPath isEqual:@"hidden"]) {
        // A failure can replace a still-loading page with native controls.
        if (_searchedView.hidden) [self hideFindForView:_searchedView];
    } else if (object == _searchedView && [keyPath isEqual:@"URL"]) {
        if (_query.stringValue.length && ![change[NSKeyValueChangeOldKey] isEqual:_searchedView.URL])
            [self search:FindRefresh];
    } else {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    }
}

- (void)hideFindForView:(WKWebView *)view {
    if (!view || view != _searchedView) return;
    ++_generation;
    _searching = NO;
    _pending = FindIdle;
    [view removeObserver:self forKeyPath:@"URL"];
    [view removeObserver:self forKeyPath:@"hidden"];
    [view evaluateJavaScript:@"globalThis[Symbol.for('vein.find.cleanup')]?.()"
                     inFrame:nil inContentWorld:_world completionHandler:nil];
    _searchedView = nil;
    NSResponder *first = _browser.window.firstResponder;
    if (!view.hidden && (_query.currentEditor ||
        ([first isKindOfClass:NSView.class] && [(NSView *)first isDescendantOf:_bar])))
        [_browser.window makeFirstResponder:view];
    [_bar removeFromSuperview];
    _query.stringValue = @"";
    _status.stringValue = @"";
    _total = _moves = 0;
}

- (void)done:(id)sender {
    [self hideFindForView:_searchedView];
    if (!_browser.webView.hidden) [_browser.window makeFirstResponder:_browser.webView];
}

- (void)willHideWebView:(WKWebView *)view { [self hideFindForView:view]; }
- (void)willCloseWebView:(WKWebView *)view { [self hideFindForView:view]; }
- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    [self hideFindForView:view];
}
- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    [self hideFindForView:view];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view { [self hideFindForView:view]; }

- (void)search:(FindRequest)request {
    WKWebView *view = _searchedView;
    if (!view) return;
    // Keep at most one pending scan. A user action takes precedence over
    // a passive URL refresh, even if both arrive during the same scan.
    if (_searching) {
        _pending = MAX(_pending, request);
        return;
    }
    NSUInteger generation = _generation;
    NSString *query = _query.stringValue;
    int64_t position = _total > 0
        ? vein_find_position(_total, _moves)
        : (_moves < 0 ? _moves : _moves + 1);
    _status.stringValue = @"";
    NSString *script = VeinFindScript();
    if (!script) {
        _status.stringValue = @"Find unavailable";
        return;
    }
    // WebKit's findString: only reports a boolean. Count and highlight
    // together in an isolated world, passing the literal as data.
    _searching = YES;
    NSDictionary *arguments = @{@"query": query, @"position": @(position), @"scrollToMatch": @(request == FindReveal)};
    [view callAsyncJavaScript:script arguments:arguments
        inFrame:nil inContentWorld:_world completionHandler:^(id result, NSError *error) {
        if (generation != self->_generation || view != self->_searchedView) return;
        self->_searching = NO;
        FindRequest pending = self->_pending;
        self->_pending = FindIdle;
        if (pending == FindReveal) {
            [self search:FindReveal];
            return;
        }
        if (error) {
            if (pending == FindRefresh) [self search:request];
            else self->_status.stringValue = @"Find unavailable";
            return;
        }
        self->_total = [result longLongValue];
        // Store the wrapped ordinal so appending text can't move the
        // highlight. Finish a requested move before any passive refresh.
        int64_t target = vein_find_position(self->_total, self->_moves);
        int64_t resolved = self->_total > 0
            ? vein_find_position(self->_total, position < 0 ? position : position - 1)
            : 0;
        self->_moves = target ? target - 1 : 0;
        if (target && target != resolved) {
            [self search:request];
        } else if (pending == FindRefresh) {
            [self search:FindRefresh];
        } else if (!target) {
            self->_status.stringValue = query.length ? @"No matches" : @"";
        } else {
            self->_status.stringValue = [NSString stringWithFormat:@"%lld of %lld", target, self->_total];
        }
    }];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    _total = -1;
    _moves = 0;
    [self search:FindReveal];
}

- (void)moveBy:(int)direction {
    // After a miss, Next should find the first newly loaded match.
    // Further keys while counting still move relative to that match.
    if (_total != 0 || direction < 0) _moves += direction;
    if (_total == 0) _total = -1;
    [self search:FindReveal];
}

- (void)previous:(id)sender { [self moveBy:-1]; }
- (void)next:(id)sender { [self moveBy:1]; }

- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (command == @selector(cancelOperation:)) {
        [self done:nil];
    } else if (command == @selector(insertNewline:)) {
        if (NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift) [self previous:nil];
        else [self next:nil];
    } else {
        return NO;
    }
    return YES;
}
@end
