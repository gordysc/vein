#import "TestApp.h"
#import "Navigation.h"

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Navigation check failed at line %d: %s\n", __LINE__, #condition); exit(1); \
} } while (0)

// An isolated search hook with no web view or installed providers.
@interface SearchProbe : NSObject <VeinSearchProvider>
@property(nonatomic) NSTextField *addressField;
@property(nonatomic) NSStackView *leadingControls;
@property(nonatomic) WKWebView *webView;
@property(nonatomic) NSMutableArray *queries;
@end

@implementation SearchProbe
- (NSArray *)features { return @[self]; }
- (NSURL *)searchURLForTerms:(NSString *)terms {
    [self.queries addObject:terms];
    return nil;
}
@end

static void CheckSearch(void) {
    SearchProbe *probe = [SearchProbe new];
    probe.addressField = [NSTextField new];
    probe.leadingControls = [NSStackView new];
    probe.queries = [NSMutableArray array];
    VeinNavigation *nav = [[VeinNavigation alloc] initWithBrowser:(id)probe];
    [nav submitAddress:@"node.js tutorial"];
    [nav submitAddress:@"file:///private"];
    [nav submitAddress:@"localhost:8080"];
    [nav submitAddress:@"https://127.0.0.1/"];
    CHECK([probe.queries isEqual:@[@"node.js tutorial"]]);
    [nav windowWillClose];
}

static NSProgressIndicator *Spinner(VeinBrowser *browser) {
    for (NSView *view in browser.leadingControls.arrangedSubviews) {
        if ([view isKindOfClass:NSProgressIndicator.class]) return (NSProgressIndicator *)view;
    }
    return nil;
}

static NSButton *Button(VeinBrowser *browser, SEL action) {
    for (NSView *view in browser.leadingControls.arrangedSubviews) {
        if ([view isKindOfClass:NSButton.class] && [(NSButton *)view action] == action) {
            return (NSButton *)view;
        }
    }
    return nil;
}

static void Submit(VeinBrowser *browser, NSString *address) {
    [browser focusAddress];
    NSTextView *editor = (NSTextView *)browser.addressField.currentEditor;
    CHECK(editor);
    [editor selectAll:nil];
    [editor insertText:address replacementRange:editor.selectedRange];
    [editor doCommandBySelector:@selector(insertNewline:)];
}

static BOOL Signal(NSString *name) {
    NSString *directory = NSProcessInfo.processInfo.environment[@"VEIN_NAV_SIGNALS"];
    return [NSFileManager.defaultManager fileExistsAtPath:[directory stringByAppendingPathComponent:name]];
}

static void CheckParsing(void) {
    CHECK([[VeinNavigation URLForAddress:@" example.org:8443/a b?q=x#part "].absoluteString
        isEqual:@"https://example.org:8443/a%20b?q=x#part"]);
    CHECK([[VeinNavigation URLForAddress:@"https://example.org"].scheme isEqual:@"https"]);
    CHECK([[VeinNavigation URLForAddress:@"localhost"].scheme isEqual:@"https"]);
    CHECK([[VeinNavigation URLForAddress:@"[::1]:9999"].port isEqual:@9999]);
    CHECK([[VeinNavigation URLForAddress:@"bücher.example"].host isEqual:@"xn--bcher-kva.example"]);
    for (NSString *input in @[@"", @"a query", @"data:text/html,hi", @"file:///tmp",
                              @"javascript:42", @"http://", @"https://bad host",
                              @"ftp://example.org", @"example.org:99999"]) {
        CHECK(![VeinNavigation URLForAddress:input]);
    }
}

void VeinTest(VeinBrowser *browser) {
    CheckParsing();
    CheckSearch();
    WKWebView *view = browser.webView;
    VeinNavigation *nav = [browser featureOfClass:VeinNavigation.class];
    CHECK(nav && ![nav openURL:[NSURL URLWithString:@"javascript:42"]]);
    NSButton *back = Button(browser, @selector(goBack:));
    NSButton *forward = Button(browser, @selector(goForward:));
    CHECK(back && forward);
    NSString *base = NSProcessInfo.processInfo.environment[@"VEIN_NAV_URL"];
    CHECK([base hasPrefix:@"http://127.0.0.1:"]);
    NSString *(^url)(NSString *) = ^(NSString *path) { return [base stringByAppendingString:path]; };
    BOOL (^at)(NSString *) = ^BOOL(NSString *path) {
        return !view.loading && [view.URL.absoluteString isEqual:url(path)]
            && [browser.addressField.stringValue isEqual:url(path)]
            && Button(browser, @selector(reload:)).enabled;
    };
    __block NSUInteger entries;
    __block NSUInteger step = 0;
    [NSTimer scheduledTimerWithTimeInterval:0.025 repeats:YES block:^(NSTimer *timer) {
        switch (step) {
            case 0:
                if (view.loading || ![browser isStartPage:view.URL]) return;
                Submit(browser, @"javascript:42");
                CHECK(!view.loading && browser.addressField.currentEditor);
                Submit(browser, url(@"/a"));
                break;
            case 1:
                if (!at(@"/a")) return;
                CHECK(!forward.enabled);
                [view evaluateJavaScript:@"document.querySelector('a').click()" completionHandler:nil];
                break;
            case 2:
                if (!at(@"/b")) return;
                CHECK(back.enabled && !forward.enabled);
                [browser focusAddress];
                [back performClick:nil];
                break;
            case 3:
                if (Signal(@"back") && !Signal(@"continue")) {
                    CHECK([browser.addressField.stringValue isEqual:url(@"/b")]);
                    NSString *dir = NSProcessInfo.processInfo.environment[@"VEIN_NAV_SIGNALS"];
                    CHECK([NSFileManager.defaultManager createFileAtPath:[dir stringByAppendingPathComponent:@"continue"]
                                                               contents:nil attributes:nil]);
                }
                if (!at(@"/a")) return;
                CHECK(forward.enabled);
                Submit(browser, url(@"/c"));
                break;
            case 4:
                if (!at(@"/c")) return;
                CHECK(back.enabled && !forward.enabled && !nav.canGoForward);
                entries = view.backForwardList.backList.count;
                [Button(browser, @selector(reload:)) performClick:nil];
                break;
            case 5:
                if (!at(@"/c") || ![view.title isEqual:@"/c-2"]) return;
                CHECK(entries == view.backForwardList.backList.count);
                [view evaluateJavaScript:@"history.pushState({}, '', '/pushed')" completionHandler:nil];
                break;
            case 6:
                if (!at(@"/pushed")) return;
                [view evaluateJavaScript:@"history.replaceState({}, '', '/changed#hash')" completionHandler:nil];
                break;
            case 7:
                if (!at(@"/changed#hash")) return;
                [back performClick:nil];
                break;
            case 8:
                if (!at(@"/c") || !forward.enabled) return;
                [forward performClick:nil];
                break;
            case 9:
                if (!at(@"/changed#hash")) return;
                CHECK(!forward.enabled);
                Submit(browser, url(@"/stop"));
                break;
            case 10:
                if (!Signal(@"stop") || !Button(browser, @selector(stop:)).enabled) return;
                CHECK(nav.canStop && !nav.canReload);
                CHECK(Spinner(browser) && !Spinner(browser).hidden);
                CHECK([browser.addressField.stringValue isEqual:url(@"/stop")]);
                [Button(browser, @selector(stop:)) performClick:nil];
                break;
            case 11:
                if (!Signal(@"stop.closed") || !at(@"/changed#hash")) return;
                CHECK(!Spinner(browser) || Spinner(browser).hidden);
                Submit(browser, url(@"/superseded"));
                break;
            case 12:
                if (!Signal(@"superseded") || !nav.canStop) return;
                CHECK([browser.addressField.stringValue isEqual:url(@"/superseded")]);
                Submit(browser, url(@"/a"));
                [browser focusAddress];
                [browser.addressField.currentEditor selectAll:nil];
                [browser.addressField.currentEditor insertText:@"still editing"];
                break;
            case 13:
                if (!Signal(@"superseded.closed") || view.loading || ![view.URL.path isEqual:@"/a"]) return;
                CHECK([browser.addressField.currentEditor.string isEqual:@"still editing"]);
                CHECK(nav.canReload && !nav.canStop);
                [browser.window makeFirstResponder:view];
                break;
            case 14: {
                if (!at(@"/a")) return;
                CHECK(!forward.enabled);
                [browser focusAddress];
                WKWebView *blank = [browser newWebView];
                [browser showWebView:blank];
                CHECK(!back.enabled && !forward.enabled && !nav.canReload);
                CHECK(browser.addressField.stringValue.length == 0);
                [browser showWebView:view];
                CHECK(at(@"/a") && back.enabled);
                [browser closeWebView:blank];
                [view goToBackForwardListItem:view.backForwardList.backList.firstObject];
                break;
            }
            case 15:
                if (view.loading || ![browser isStartPage:view.URL] || !forward.enabled) return;
                CHECK(!back.enabled && browser.addressField.stringValue.length == 0);
                CHECK([nav openURL:[NSURL URLWithString:url(@"/p1")]]);
                CHECK([nav openURL:[NSURL URLWithString:url(@"/drop")]]);
                break;
            case 16:
                // A recovery feature may present its own destination panel.
                if (view.loading || (!view.hidden && !browser.addressField.currentEditor)) return;
                if (!view.hidden) {
                    CHECK([browser.addressField.currentEditor.string isEqual:url(@"/drop")]);
                    [nav goForward:nil];
                }
                break;
            case 17:
                if (!view.hidden && !at(@"/a")) return;
                [browser.window makeFirstResponder:nil];
                [browser closeWebView:view];
                CHECK(!back.enabled && !forward.enabled && !Button(browser, @selector(reload:)).enabled);
                CHECK(browser.addressField.stringValue.length == 0);
                [timer invalidate];
                VeinTestPass(browser);
                return;
        }
        fprintf(stderr, "Navigation step %lu passed\n", (unsigned long)step++);
    }];
}
