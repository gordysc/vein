#import "TestApp.h"
#import "Tabs.h"
#import <objc/runtime.h>

#define CHECK(c) do { if (!(c)) { fprintf(stderr, "Contexts check failed at line %d: %s\n", __LINE__, #c); exit(1); } } while (0)
#define WAIT(c) do { NSDate *end = [NSDate dateWithTimeIntervalSinceNow:5]; while (!(c)) { \
    CHECK(end.timeIntervalSinceNow > 0); \
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; \
} } while (0)

// Substitute only the app-launch boundary. Even if cancellation regresses,
// this test cannot invoke the user's mail client.
@interface TestWorkspace : NSObject
@property NSInteger opens;
@property NSURL *destination;
@end
@implementation TestWorkspace
- (NSURL *)URLForApplicationToOpenURL:(NSURL *)url { return [NSURL fileURLWithPath:@"/fake.app"]; }
- (BOOL)openURL:(NSURL *)url { self.opens++; self.destination = url; return YES; }
@end

static void Click(WKWebView *view, NSInteger row) {
    CGFloat y = row * 50 + 25;
    NSPoint point = [view convertPoint:NSMakePoint(40, view.flipped ? y : NSHeight(view.bounds) - y) toView:nil];
    NSView *hit = [view hitTest:[view.superview convertPoint:point fromView:nil]];
    CHECK(hit);
    for (NSNumber *type in @[@(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp)]) {
        NSEvent *event = [NSEvent mouseEventWithType:type.integerValue location:point
            modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:view.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
        if (event.type == NSEventTypeLeftMouseDown) [hit mouseDown:event];
        else [hit mouseUp:event];
    }
}

static NSView *Find(NSView *view, NSString *label, BOOL button) {
    if (button && [view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:label]) return view;
    if (!button && [view isKindOfClass:NSTextField.class] && [[(NSTextField *)view stringValue] containsString:label]) return view;
    for (NSView *child in view.subviews) {
        NSView *match = Find(child, label, button);
        if (match) return match;
    }
    return nil;
}

static void Choose(NSWindow *window, NSString *label) {
    WAIT(Find(window.attachedSheet.contentView, label, YES));
    [(NSButton *)Find(window.attachedSheet.contentView, label, YES) performClick:nil];
    WAIT(!Find(window.attachedSheet.contentView, label, YES));
}

static id Evaluate(WKWebView *view, NSString *script) {
    __block BOOL done = NO;
    __block id value;
    [view evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        CHECK(!error);
        value = result;
        done = YES;
    }];
    WAIT(done);
    return value;
}

void VeinTest(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    WKWebView *view = browser.webView;
    NSWindow *window = browser.window;
    TestWorkspace *workspace = [TestWorkspace new];
    Method getter = class_getInstanceMethod(NSClassFromString(@"VeinContexts"), NSSelectorFromString(@"workspace"));
    CHECK(getter);
    method_setImplementation(getter, imp_implementationWithBlock(^id(id receiver) { return workspace; }));

    NSString *site = NSProcessInfo.processInfo.environment[@"VEIN_CONTEXT_URL"];
    CHECK([site hasPrefix:@"http://127.0.0.1:"]);
    NSURL *start = [NSURL URLWithString:[site stringByAppendingString:@"/start"]];
    WAIT(!view.loading && [browser isStartPage:view.URL]);
    [view loadRequest:[NSURLRequest requestWithURL:start]];
    WAIT(!view.loading && [view.title isEqual:@"Blocked"]);
    CHECK(tabs.webViews.count == 1);

    Click(view, 0);
    WAIT(tabs.webViews.count == 2 && browser.webView != view);
    WKWebView *child = browser.webView;
    WAIT(!child.loading && [child.URL.path isEqual:@"/child"]);
    CHECK([Evaluate(child, @"opener === null") boolValue]);
    [tabs closeWebView:child];
    WAIT(browser.webView == view);

    Click(view, 1);
    WAIT([view.title isEqual:@"Signed in"] && tabs.webViews.count == 1);
    CHECK(browser.webView == view);

    Click(view, 2);
    WAIT(Find(window.attachedSheet.contentView, site, NO));
    CHECK(Find(window.attachedSheet.contentView, @"mailto", NO));
    CHECK(workspace.opens == 0);
    Choose(window, @"Cancel");
    CHECK(workspace.opens == 0);
    Click(view, 2);
    Choose(window, @"Open");
    WAIT(workspace.opens == 1);
    CHECK([workspace.destination.absoluteString isEqual:@"mailto:test@example.invalid"]);

    Click(view, 3);
    WAIT(Find(window.attachedSheet.contentView, @"First", NO));
    CHECK(Find(window.attachedSheet.contentView, @"Close Tab", YES));
    Choose(window, @"OK");
    WAIT([view.title isEqual:@"Done"]);
    CHECK(!window.attachedSheet);

    Click(view, 8);
    Click(view, 6);
    WAIT(Find(window.attachedSheet.contentView, @"Continue?", NO));
    Choose(window, @"Cancel");
    WAIT([view.title isEqual:@"No"]);
    CHECK(workspace.opens == 1);
    Click(view, 7);
    WAIT(Find(window.attachedSheet.contentView, @"Sample", NO));
    Choose(window, @"OK");
    WAIT([view.title isEqual:@"Sample"]);

    Click(view, 4);
    WAIT([Evaluate(view, @"document.activeElement.tagName") isEqual:@"INPUT"]);
    [window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
        characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7]];
    WAIT([Evaluate(view, @"document.querySelector('input').value") isEqual:@"x"]);
    Click(view, 5);
    Choose(window, @"Cancel");
    CHECK([view.URL isEqual:start]);
    [tabs closeWebView:view];
    Choose(window, @"Cancel");
    CHECK(browser.webView == view);
    [window performClose:nil];
    Choose(window, @"Cancel");
    CHECK(window.visible);
    Click(view, 3);
    Choose(window, @"Close Tab");
    Choose(window, @"Leave");
    WAIT(![tabs.webViews containsObject:view]);
    VeinTestPass(browser);
}
