#import "TestApp.h"
#import "Navigation.h"
#import "Tabs.h"

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Tab check failed on line %d: %s\n", __LINE__, #condition); exit(1); \
} } while (0)

static NSURLRequest *Request(NSString *path) {
    NSString *origin = NSProcessInfo.processInfo.environment[@"VEIN_TABS_URL"];
    CHECK([origin hasPrefix:@"http://127.0.0.1:"]);
    return [NSURLRequest requestWithURL:[NSURL URLWithString:[origin stringByAppendingString:path]]];
}

static void Wait(int line, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!ready()) {
        if (deadline.timeIntervalSinceNow < 0) {
            fprintf(stderr, "Timed out waiting for tab check on line %d\n", line);
            exit(1);
        }
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}
#define WAIT(condition) Wait(__LINE__, ^BOOL { return (condition); })

static id Evaluate(WKWebView *view, NSString *script) {
    __block id value;
    __block BOOL done = NO;
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        CHECK(!error);
        value = result;
        done = YES;
    }];
    WAIT(done);
    return value;
}

static NSButton *Button(NSView *root, NSString *label) {
    if ([root isKindOfClass:NSButton.class] && [root.accessibilityLabel isEqual:label]) return (id)root;
    for (NSView *child in root.subviews) {
        NSButton *found = Button(child, label);
        if (found) return found;
    }
    return nil;
}

static void ClickLink(WKWebView *view, BOOL middle) {
    NSPoint local = NSMakePoint(40, view.flipped ? 30 : NSHeight(view.bounds) - 30);
    NSView *hit = [view hitTest:[view convertPoint:local toView:view.superview]];
    CHECK(hit);
    NSPoint point = [view convertPoint:local toView:nil];
    NSArray *types = middle ? @[@(NSEventTypeOtherMouseDown), @(NSEventTypeOtherMouseUp)] :
                              @[@(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp)];
    for (NSNumber *type in types) {
        NSEvent *event = [NSEvent mouseEventWithType:type.integerValue location:point
            modifierFlags:middle ? 0 : NSEventModifierFlagCommand timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:view.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
        if (middle) {
            CGEventRef mouse = event.CGEvent;
            CGEventSetIntegerValueField(mouse, kCGMouseEventButtonNumber, kCGMouseButtonCenter);
            event = [NSEvent eventWithCGEvent:mouse];
            if (event.type == NSEventTypeOtherMouseDown) [hit otherMouseDown:event];
            else [hit otherMouseUp:event];
        } else if (event.type == NSEventTypeLeftMouseDown) [hit mouseDown:event];
        else [hit mouseUp:event];
    }
}

void VeinTest(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    VeinNavigation *navigation = [browser featureOfClass:NSClassFromString(@"VeinNavigation")];
    WKWebView *first = browser.webView;
    CHECK(tabs.webViews.count == 1 && tabs.webViews.firstObject == first);
    WAIT(!first.loading && [browser isStartPage:first.URL]);
    [browser.window makeFirstResponder:first];
    [first loadRequest:Request(@"/first")];
    WAIT(!first.loading && [first.title isEqual:@"First"]);
    WAIT([browser.addressField.stringValue isEqual:first.URL.absoluteString]);
    Evaluate(first, @"entry.value = 'keep me'");
    ClickLink(first, NO);
    WAIT(tabs.webViews.count == 2);
    WKWebView *second = tabs.webViews.lastObject;
    WAIT(!second.loading && [second.title isEqual:@"Second"]);
    CHECK(browser.webView == first && [first.URL.path isEqual:@"/first"]);
    CHECK([browser.addressField.stringValue isEqual:first.URL.absoluteString]);
    CHECK([browser.window.title containsString:@"First"]);
    CHECK(Button(browser.topRows, @"First").accessibilitySelected);
    CHECK(!Button(browser.topRows, @"Second").accessibilitySelected);
    ClickLink(first, YES);
    WAIT(tabs.webViews.count == 3);
    WKWebView *middle = tabs.webViews.lastObject;
    WAIT(!middle.loading && [middle.title isEqual:@"Second"]);
    CHECK(browser.webView == first && [first.URL.path isEqual:@"/first"]);
    [tabs closeWebView:middle];
    WAIT(tabs.webViews.count == 2);
    Evaluate(first, @"window.scrollTo(0, 850)");
    WAIT([Evaluate(first, @"scrollY") intValue] == 850);
    [Button(browser.topRows, @"Second") performClick:nil];
    CHECK(browser.webView == second && !navigation.canGoBack);
    [second loadRequest:Request(@"/third")];
    WAIT(!second.loading && [second.title isEqual:@"Third"] && navigation.canGoBack);
    [navigation goBack:nil];
    WAIT(!second.loading && [second.title isEqual:@"Second"] && navigation.canGoForward);
    [tabs selectWebView:first];
    CHECK([browser.addressField.stringValue isEqual:first.URL.absoluteString]);
    CHECK(!navigation.canGoForward && !navigation.canStop);
    CHECK([Evaluate(first, @"entry.value") isEqual:@"keep me"]);
    CHECK([Evaluate(first, @"scrollY") intValue] == 850);
    [tabs selectWebView:second];
    CHECK(navigation.canGoForward && [browser.addressField.stringValue isEqual:second.URL.absoluteString]);
    CHECK([browser.window.title containsString:@"Second"]);
    CHECK(Button(browser.topRows, @"Second").accessibilitySelected);

    [Button(browser.topRows, @"New Tab") performClick:nil];
    WKWebView *start = browser.webView;
    CHECK(start != second && tabs.webViews.count == 3);
    CHECK(browser.addressField.currentEditor != nil);
    WAIT(!start.loading && [browser isStartPage:start.URL] && start.title.length);
    NSStackView *accessories = [tabs accessoriesForWebView:start];
    NSButton *startButton = Button(browser.topRows, start.title);
    CHECK(accessories && startButton);
    [startButton.menu performActionForItemAtIndex:0];
    CHECK(([tabs.webViews isEqual:@[first, start, second]]));
    CHECK(browser.webView == start);
    CHECK([tabs accessoriesForWebView:start] == accessories);
    [browser.addressField.currentEditor insertText:@"draft"];
    [tabs closeWebView:start];
    WAIT(browser.webView == second);
    CHECK([browser.addressField.stringValue isEqual:second.URL.absoluteString]);
    CHECK(![tabs accessoriesForWebView:start]);
    [Button(browser.topRows, @"Close Tab, Second") performClick:nil];
    WAIT(browser.webView == first && tabs.webViews.count == 1);
    [tabs closeWebView:second];
    [tabs selectWebView:second];
    CHECK(browser.webView == first);

    WKWebViewConfiguration *config = first.configuration;
    WKWebView *popup = [tabs openWithConfiguration:config background:YES];
    CHECK(browser.webView == first && !popup.URL && !popup.loading);
    CHECK(popup.configuration.websiteDataStore == config.websiteDataStore);
    [tabs closeWebViewWithoutConfirmation:popup];
    CHECK(tabs.webViews.count == 1 && tabs.tabCount == 1 && browser.webView == first);

    // Verify O(1) lookup, incremental pinnedCount, selection updates, and lazy context menu state.
    NSMutableArray<WKWebView *> *batch = [NSMutableArray array];
    for (int i = 0; i < 12; i++) {
        [batch addObject:[tabs openWithConfiguration:config background:YES]];
    }
    CHECK(tabs.tabCount == 13 && tabs.pinnedCount == 0);
    for (NSUInteger i = 0; i < tabs.tabCount; i++) {
        WKWebView *v = tabs.webViews[i];
        CHECK([tabs webViewAtIndex:i] == v && [tabs containsWebView:v]);
    }
    CHECK([tabs webViewAtIndex:tabs.tabCount] == nil);
    // Pin a tab before its lazy context menu has ever been accessed.
    WKWebView *lazyPinned = batch[5];
    [tabs setPinned:YES forWebView:lazyPinned];
    [tabs setPinned:YES forWebView:batch[2]];
    CHECK(tabs.pinnedCount == 2 && [tabs isPinnedWebView:lazyPinned] && [tabs isPinnedWebView:batch[2]]);
    CHECK([tabs webViewAtIndex:0] == lazyPinned && [tabs webViewAtIndex:1] == batch[2]);
    NSButton *lazyButton = (NSButton *)[tabs accessoriesForWebView:lazyPinned].superview.subviews.firstObject;
    NSMenu *lazyMenu = lazyButton.menu;
    CHECK([lazyMenu itemWithTitle:@"Unpin Tab"] != nil);
    CHECK(![lazyMenu itemWithTitle:@"Close Pinned Tab"].hidden);
    [tabs moveWebView:lazyPinned toIndex:1];
    CHECK([tabs webViewAtIndex:0] == batch[2] && [tabs webViewAtIndex:1] == lazyPinned);
    // Selection switches update old and new button states without losing invariants.
    [tabs selectWebView:batch[9]];
    NSButton *b9 = (NSButton *)[tabs accessoriesForWebView:batch[9]].superview.subviews.firstObject;
    NSButton *bFirst = (NSButton *)[tabs accessoriesForWebView:first].superview.subviews.firstObject;
    CHECK(b9.accessibilitySelected && b9.state == NSControlStateValueOn);
    CHECK(!bFirst.accessibilitySelected && bFirst.state == NSControlStateValueOff);
    [tabs selectWebView:first];
    CHECK(!b9.accessibilitySelected && b9.state == NSControlStateValueOff);
    CHECK(bFirst.accessibilitySelected && bFirst.state == NSControlStateValueOn);
    [tabs setPinned:NO forWebView:batch[2]];
    CHECK(tabs.pinnedCount == 1 && ![tabs isPinnedWebView:batch[2]]);
    [tabs closeWebViewWithoutConfirmation:lazyPinned];
    CHECK(tabs.pinnedCount == 0 && ![tabs containsWebView:lazyPinned] && ![tabs accessoriesForWebView:lazyPinned]);
    for (WKWebView *v in batch) {
        if ([tabs containsWebView:v]) [tabs closeWebViewWithoutConfirmation:v];
    }
    CHECK(tabs.tabCount == 1 && tabs.pinnedCount == 0 && browser.webView == first);

    // Both pages have committed their titles but are waiting for the final bytes.
    WKWebView *left = [tabs openRequest:Request(@"/left") background:NO];
    WKWebView *right = [tabs openRequest:Request(@"/right") background:YES];
    WAIT([left.title isEqual:@"Left"] && [right.title isEqual:@"Right"]);
    CHECK(left.loading && right.loading && browser.webView == left && navigation.canStop);
    CHECK(Button(browser.topRows, @"Loading Left") && Button(browser.topRows, @"Loading Right"));
    [tabs selectWebView:right];
    CHECK(navigation.canStop && [browser.addressField.stringValue isEqual:right.URL.absoluteString]);
    [tabs selectWebView:left];
    CHECK(navigation.canStop && [browser.addressField.stringValue isEqual:left.URL.absoluteString]);
    [tabs closeWebView:left];
    WAIT(browser.webView == right && !left.loading);
    CHECK(navigation.canStop && right.loading);
    // Force a late KVO change from the retained, detached view.
    Evaluate(left, @"document.title = 'Closed'");
    WAIT([left.title isEqual:@"Closed"]);
    CHECK(!Button(browser.topRows, @"Closed") && !Button(browser.topRows, @"Loading Closed"));
    CHECK([browser.window.title containsString:@"Right"]);
    CHECK([browser.addressField.stringValue isEqual:right.URL.absoluteString]);
    CHECK(navigation.canStop && browser.webView == right);
    Evaluate(right, @"fetch('/release'); void 0");
    WAIT(!right.loading && !navigation.canStop);
    CHECK([right.title isEqual:@"Right"] && [browser.addressField.stringValue isEqual:right.URL.absoluteString]);
    [tabs closeWebView:first];
    WAIT(tabs.webViews.count == 1 && browser.webView == right);
    [tabs closeWebView:right];
    WAIT(browser.webView != right && [browser isStartPage:browser.webView.URL] && !browser.webView.loading);
    CHECK(tabs.webViews.count == 1 && tabs.webViews.firstObject == browser.webView);
    CHECK(browser.addressField.currentEditor != nil && !navigation.canGoBack);
    VeinTestPass(browser);
}
