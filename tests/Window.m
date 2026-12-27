#import "TestApp.h"

static void check(BOOL condition, const char *stage, const char *message) {
    if (condition) return;
    fprintf(stderr, "Window failure %s\n", stage);
    fprintf(stderr, "Window smoke test failed: %s\n", message);
    exit(1);
}

@interface CloseProbe : NSObject <VeinFeature>
@property(nonatomic) NSUInteger requests;
@property(nonatomic) BOOL allow;
@end

@implementation CloseProbe
VEIN_FEATURE(CloseProbe)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    return [super init];
}

- (BOOL)windowShouldClose {
    self.requests++;
    check(self.requests <= 2, "close", "duplicate close request");
    return self.allow;
}

- (void)windowWillClose {
    check(self.allow && self.requests == 2, "close", "closed without approval");
}
@end

static void checkExit(VeinBrowser *browser, BOOL quit) {
    CloseProbe *probe = [browser featureOfClass:CloseProbe.class];
    NSMenu *app = [NSApp.mainMenu itemAtIndex:0].submenu;
    NSMenuItem *item = [app itemWithTitle:@"Quit Vein"];
    void (^requestExit)(void) = ^{
        if (quit) {
            check([item.keyEquivalent isEqual:@"q"] && [NSApp sendAction:item.action to:NSApp from:item],
                  "quit", "Quit command missing");
        } else {
            [browser.window performClose:nil];
        }
    };
    requestExit();
    check(probe.requests == 1 && browser.window.visible, "close", "veto did not keep the window open");
    probe.allow = YES;
    VeinTestMarkPassed();
    requestExit();
}

static void checkLayout(VeinBrowser *browser, NSSize size) {
    NSWindow *window = browser.window;
    [window setContentSize:size];
    NSView *content = window.contentView;
    [content layoutSubtreeIfNeeded];
    NSView *toolbar = browser.addressField.superview;
    NSRect bar = [toolbar convertRect:toolbar.bounds toView:content];
    NSRect page = [browser.webView convertRect:browser.webView.bounds toView:content];
    NSRect bottom = [browser.bottomRows convertRect:browser.bottomRows.bounds toView:content];
    check(!toolbar.hasAmbiguousLayout && !browser.webView.superview.hasAmbiguousLayout,
          "layout", "ambiguous toolbar or page layout");
    check(bar.size.height <= 64 && NSMinY(page) == NSMaxY(bottom),
          "layout", "unexpected toolbar height or gap below page");
    check(NSContainsRect(content.bounds, bar) && NSContainsRect(content.bounds, page),
          "layout", "toolbar or page extends beyond the window");
    check(NSEqualRects(browser.webView.frame, browser.webView.superview.bounds) &&
          page.size.width == content.bounds.size.width && page.size.height > 100 &&
          NSMaxY(page) == NSMinY(bar), "layout", "web view did not fill remaining space");
    for (NSView *control in @[browser.leadingControls, browser.addressField, browser.trailingControls]) {
        if (NSIsEmptyRect(control.frame) && control == browser.trailingControls) continue;
        check(!control.hiddenOrHasHiddenAncestor && NSContainsRect(bar, [control convertRect:control.bounds toView:content]),
              "layout", "toolbar control hidden or clipped");
    }
    check(browser.addressField.frame.size.width > 100, "layout", "address field collapsed");
}

void VeinTest(VeinBrowser *browser) {
    BOOL fixture = getenv("VEIN_TEST_START_PAGE") != NULL;
    if (!fixture) {
        BOOL dark = [NSProcessInfo.processInfo.environment[@"VEIN_TEST_APPEARANCE"] isEqual:@"DarkAqua"];
        NSApp.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    }
    NSUInteger count = 0;
    for (NSWindow *window in NSApp.windows) {
        if (window.visible && [window.windowController isKindOfClass:VeinBrowser.class]) count++;
    }
    check(count == 1, "launch", "expected one visible browser window");
    check((browser.window.styleMask & NSWindowStyleMaskResizable) != 0, "launch", "window cannot resize");
    checkLayout(browser, browser.window.contentMinSize);
    checkLayout(browser, NSMakeSize(940, 620));

    WKWebView *view = browser.webView;
    NSString *expectedTitle = fixture ? @"Vein fixture ready" : @"Vein";
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
        // WebKit can finish loading before it delivers a scripted title.
        if (view.loading || ![view.title isEqual:expectedTitle]) {
            check(deadline.timeIntervalSinceNow > 0, view.loading ? "load" : "title",
                  "start page did not finish with the expected title");
            return;
        }
        [timer invalidate];
        check([browser isStartPage:view.URL], "url", "unexpected start URL");
        check(browser.addressField.currentEditor != nil &&
              browser.window.firstResponder == browser.addressField.currentEditor,
              "focus", "address field lacks focus");
        check([browser.window.title isEqual:expectedTitle],
              "title", "page title did not reach the window");
        [view evaluateJavaScript:
            @"document.readyState === 'complete' && document.images[0].naturalWidth === 256 && "
             "document.images[0].src === new URL('256x256.png', location.href).href && "
             "performance.getEntriesByType('resource').every(r => r.name.startsWith('file:'))"
            completionHandler:^(id result, NSError *error) {
                check(!error && [result boolValue], "resources", "missing local image or unexpected resource");
                [browser.window makeFirstResponder:view];
                // A background CI launch has no key window for the responder chain.
                NSMenu *file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
                NSMenuItem *location = [file itemWithTitle:@"Open Location…"];
                check([location.keyEquivalent isEqual:@"l"] &&
                      [NSApp sendAction:location.action to:browser from:location] &&
                      browser.addressField.currentEditor != nil, "location", "Open Location did not return focus");
                checkExit(browser, !fixture);
            }];
    }];
}
