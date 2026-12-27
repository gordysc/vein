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

static void Submit(VeinBrowser *browser, NSURL *url) {
    [browser focusAddress];
    NSTextView *editor = (NSTextView *)browser.addressField.currentEditor;
    Check(editor);
    [editor selectAll:nil];
    [editor insertText:url.absoluteString replacementRange:editor.selectedRange];
    [editor doCommandBySelector:@selector(insertNewline:)];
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
    Check(controls && [base.host isEqualToString:@"127.0.0.1"]);
    NSURL *target = [NSURL URLWithString:@"recover?q=%3Cscript%3E&b=2" relativeToURL:base].absoluteURL;
    __block WKNavigation *first;
    __block WKBackForwardListItem *original;
    __block NSView *firstDrop;
    __block WKBackForwardListItem *h2, *h8;
    __block int page = 1;
    NSString *offline = NSProcessInfo.processInfo.environment[@"VEIN_ERRORS_OFFLINE"];
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *drop = [base URLByAppendingPathComponent:@"drop"];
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
            Fail(view, first, target, NSURLErrorCancelled);
            Check(!Panel(view) && !view.hidden);
            Fail(view, first, target, NSURLErrorServerCertificateUntrusted);
            Check(!Panel(view) && !view.hidden);
            [browser focusAddress];
            NSText *editor = browser.addressField.currentEditor;
            editor.string = @"still typing";
            Fail(view, first, target, NSURLErrorCannotFindHost);
            Check(Find(Panel(view), @"Server not found"));
            Click(view, @"Back");
            Check(!Panel(view) && !view.hidden && view.backForwardList.currentItem == original);
            Check(browser.addressField.currentEditor == editor && [editor.string isEqual:@"still typing"]);
            [browser.window makeFirstResponder:view];
            Fail(view, first, target, NSURLErrorTimedOut);
            Check(Find(Panel(view), @"The request timed out"));
            Click(view, @"Back");
            Fail(view, first, target, NSURLErrorNotConnectedToInternet);
            Check(view.hidden && Find(Panel(view), @"You’re offline"));
            NSTextField *destination = (NSTextField *)Find(Panel(view), @"VeinFailureDestination");
            Check([destination.stringValue isEqualToString:target.absoluteString]);
            [browser.window.contentView layoutSubtreeIfNeeded];
            Check(Panel(view).frame.size.height > 0 && NSContainsRect(view.frame, Panel(view).frame));
            Check(!Find(Panel(view), @"<b>untrusted page text</b>"));
            Click(view, @"Retry");
            break;
        }
        case 2:
            if (![view.title isEqualToString:@"Recovered 1"] ||
                ![browser.addressField.stringValue isEqual:target.absoluteString]) return;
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
        case 5: {
            if (!controls.canStop) return;
            // A late failure for an older request cannot replace the pending page.
            NSError *late = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut
                                            userInfo:@{NSURLErrorFailingURLErrorKey:base}];
            [view.navigationDelegate webView:view didFailProvisionalNavigation:first withError:late];
            Check(!Panel(view) && !view.hidden);
            [controls stop:nil];
            break;
        }
        case 6:
            Check(!Panel(view) && !view.hidden);
            [view loadRequest:[NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"unavailable"]]];
            break;
        case 7:
            if (![view.title isEqualToString:@"Server supplied this body"]) return;
            Check(!Panel(view) && !view.hidden);
            Submit(browser, drop);
            break;
        case 8:
            if (!Panel(view)) return;
            Check(Find(Panel(view), drop.absoluteString));
            Check(!browser.addressField.currentEditor);
            firstDrop = Panel(view);
            Click(view, @"Retry");
            break;
        case 9:
            if (!Panel(view) || Panel(view) == firstDrop) return;
            Click(view, @"Back");
            Check(!Panel(view) && !view.hidden && [view.title isEqualToString:@"Server supplied this body"]);
            Submit(browser, [base URLByAppendingPathComponent:@"form"]);
            break;
        case 10:
            if (![view.title isEqual:@"Form"]) return;
            Check([browser.addressField.stringValue isEqual:view.URL.absoluteString]);
            [view evaluateJavaScript:@"document.forms[0].submit()" completionHandler:nil];
            break;
        case 11:
            if (!Panel(view)) return;
            Check(!Find(Panel(view), @"Retry"));
            Click(view, @"Back");
            Check([view.title isEqual:@"Form"]);
            [view evaluateJavaScript:@"history.pushState({}, '', '#two')" completionHandler:nil];
            break;
        case 12:
            if (![view.URL.fragment isEqual:@"two"]) return;
            Submit(browser, drop);
            break;
        case 13:
            if (!Panel(view)) return;
            [controls goBack:nil];
            break;
        case 14:
            if (view.URL.fragment || Panel(view)) return;
            Check(!view.hidden && !Panel(view));
            Submit(browser, [base URLByAppendingPathComponent:@"h1"]);
            break;
        case 15:
            if (![view.title isEqual:[NSString stringWithFormat:@"/h%d", page]]) return;
            if (page == 2) h2 = view.backForwardList.currentItem;
            if (page < 8) {
                Submit(browser, [base URLByAppendingPathComponent:[NSString stringWithFormat:@"h%d", ++page]]);
                return;
            }
            h8 = view.backForwardList.currentItem;
            Check([files createFileAtPath:offline contents:nil attributes:nil]);
            [view goToBackForwardListItem:h2];
            break;
        case 16:
            if (!Panel(view)) return;
            Click(view, @"Back");
            break;
        case 17:
            if (Panel(view)) return;
            Check([view.title isEqual:@"/h8"] && view.backForwardList.currentItem == h8);
            [view goToBackForwardListItem:h2];
            break;
        case 18:
            if (!Panel(view)) return;
            Check([files removeItemAtPath:offline error:nil]);
            Click(view, @"Retry");
            break;
        case 19:
            if (![view.title isEqual:@"/h2"]) return;
            Check(view.backForwardList.currentItem == h2 && view.backForwardList.forwardList.lastObject == h8);
            Check([browser.addressField.stringValue isEqual:view.URL.absoluteString]);
            Submit(browser, [base URLByAppendingPathComponent:@"silence.wav"]);
            break;
        case 20:
            if (![view.URL.path isEqual:@"/silence.wav"]) return;
            [timer invalidate];
            [view evaluateJavaScript:@"!!document.querySelector('audio,video')" completionHandler:^(id player, NSError *error) {
                Check(!error && [player boolValue] && !view.hidden && !Panel(view));
                VeinTestPass(browser);
            }];
            return;
        }
        fprintf(stderr, "Recovery step %d passed\n", step);
        step++;
    }];
}
