#import "TestApp.h"
#import "Navigation.h"

#define Check(condition) do { \
    if (!(condition)) { fprintf(stderr, "Recovery check failed at line %d: %s\n", __LINE__, #condition); exit(1); } \
} while (0)

static NSView *Find(NSView *root, NSString *name) {
    if ([root.identifier isEqualToString:name]) return root;
    if ([root isKindOfClass:NSButton.class] && [[(NSButton *)root title] isEqualToString:name]) return root;
    if ([root isKindOfClass:NSTextField.class] && [[(NSTextField *)root stringValue] isEqualToString:name]) return root;
    for (NSView *child in root.subviews) {
        NSView *result = Find(child, name);
        if (result) return result;
    }
    return nil;
}

static NSView *Panel(WKWebView *view) {
    return Find(view.superview, @"VeinFailure");
}

static void Click(WKWebView *view, NSString *action) {
    NSButton *button = (NSButton *)Find(Panel(view), action);
    Check(button.enabled);
    [button performClick:nil];
}

// Inject callbacks through the real delegate without changing system networking
// or terminating processes. Retry, Reload, Stop, Back and HTTP responses are real.
static void Fail(WKWebView *view, WKNavigation *navigation, NSURL *url, NSInteger code) {
    NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:@{
        NSURLErrorFailingURLErrorKey: url,
        NSLocalizedDescriptionKey: @"<b>untrusted page text</b>",
    }];
    [view.navigationDelegate webView:view didStartProvisionalNavigation:navigation];
    [view.navigationDelegate webView:view didFailProvisionalNavigation:navigation withError:error];
}

void VeinTest(VeinBrowser *browser) {
    WKWebView *view = browser.webView;
    VeinNavigation *controls = [browser featureOfClass:NSClassFromString(@"VeinNavigation")];
    NSURL *base = [NSURL URLWithString:NSProcessInfo.processInfo.environment[@"VEIN_ERRORS_URL"]];
    NSURL *target = [NSURL URLWithString:@"recover?q=%3Cscript%3E&b=2" relativeToURL:base].absoluteURL;
    __block WKNavigation *first;
    __block WKBackForwardListItem *original;
    __block int step = 0;
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
        if (view.loading && step != 5) return;
        switch (step) {
        case 0:
            first = [view loadRequest:[NSURLRequest requestWithURL:base]];
            break;
        case 1: {
            if (![view.title isEqualToString:@"First page"]) return;
            original = view.backForwardList.currentItem;
            Check(original);
            Fail(view, first, target, NSURLErrorCannotFindHost);
            Check(Find(Panel(view), @"Server not found"));
            Click(view, @"Back");
            Check(!Panel(view) && !view.hidden && view.backForwardList.currentItem == original);
            Fail(view, first, target, NSURLErrorTimedOut);
            Check(Find(Panel(view), @"The request timed out"));
            Click(view, @"Back");
            Fail(view, first, target, NSURLErrorNotConnectedToInternet);
            Check(view.hidden && Find(Panel(view), @"You’re offline"));
            NSTextField *destination = (NSTextField *)Find(Panel(view), @"VeinFailureDestination");
            Check([destination.stringValue isEqualToString:target.absoluteString]);
            Check(!Find(Panel(view), @"<b>untrusted page text</b>"));
            Click(view, @"Retry");
            break;
        }
        case 2:
            if (![view.title isEqualToString:@"Recovered 1"]) return;
            Check(!Panel(view) && !view.hidden && [view.URL isEqual:target]);
            Check(view.backForwardList.backItem == original);
            [view.navigationDelegate webViewWebContentProcessDidTerminate:view];
            Check(view.hidden && Find(Panel(view), @"The page stopped working"));
            Check(Find(Panel(view), target.absoluteString));
            [browser focusAddress];
            Check(browser.addressField.currentEditor);
            [browser.window makeFirstResponder:nil];
            Click(view, @"Retry");
            break;
        case 3:
            if (![view.title isEqualToString:@"Recovered 2"]) return;
            Check(!Panel(view) && !view.hidden && controls.canGoBack);
            [controls goBack:nil];
            break;
        case 4:
            if (![view.title isEqualToString:@"First page"]) return;
            Check(!Panel(view) && [view.URL isEqual:base]);
            [view loadRequest:[NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"stall"]]];
            break;
        case 5:
            if (!controls.canStop) return;
            [controls stop:nil];
            break;
        case 6:
            Check(!Panel(view) && !view.hidden);
            [view loadRequest:[NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"unavailable"]]];
            break;
        case 7:
            if (![view.title isEqualToString:@"Server supplied this body"]) return;
            Check(!Panel(view) && !view.hidden);
            [timer invalidate];
            VeinTestPass(browser);
            return;
        }
        step++;
    }];
}
