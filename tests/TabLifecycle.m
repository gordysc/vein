#import "TestApp.h"
#import "Tabs.h"
#import <objc/runtime.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Tab lifecycle check failed on line %d: %s\n", __LINE__, #condition); exit(1); \
} } while (0)

// Hold the answer while other actions run, just as a sheet would.
@interface TabCloseProbe : NSObject <VeinTabClosePolicy>
@property(nonatomic, copy) void (^answer)(BOOL);
@property(nonatomic) NSUInteger prompts;
@property(nonatomic) NSMutableSet<NSValue *> *pending;
@end

@implementation TabCloseProbe
VEIN_FEATURE(TabCloseProbe)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    return [super init];
}

- (void)confirmCloseWebView:(WKWebView *)view completion:(void (^)(BOOL))completion {
    self.prompts++;
    self.answer = completion;
}

- (void)willCloseWebView:(WKWebView *)view {
    if (!self.pending) return;
    NSValue *key = [NSValue valueWithNonretainedObject:view];
    CHECK([self.pending containsObject:key]);
    [self.pending removeObject:key];
}
@end

static NSEvent *Mouse(NSWindow *window, NSEventType type, NSPoint point) {
    return [NSEvent mouseEventWithType:type location:point modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
        context:nil eventNumber:1 clickCount:1 pressure:1];
}

static void CheckDrag(VeinBrowser *browser, VeinTabs *tabs) {
    WKWebView *first = browser.webView;
    WKWebView *popup = [tabs openWithConfiguration:first.configuration background:YES];
    WKWebView *last = [tabs openWithConfiguration:first.configuration background:YES];
    [tabs moveWebView:popup toIndex:0];
    [browser.window.contentView layoutSubtreeIfNeeded];
    NSView *tab = [tabs accessoriesForWebView:first].superview;
    NSButton *button = (NSButton *)tab.subviews.firstObject;
    NSPoint start = [button convertPoint:NSMakePoint(10, 10) toView:nil];
    NSPoint right = NSMakePoint(start.x + NSWidth(tab.bounds), start.y);

    // The popup closes after the first move. Returning to the starting
    // pointer position must undo the move despite the shifted indices.
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    id token = [center addObserverForName:@"VeinTabsDidChange" object:tabs queue:nil
                              usingBlock:^(__unused NSNotification *note) {
        if (tabs.webViews.lastObject == first) [tabs closeWebViewWithoutConfirmation:popup];
    }];
    [NSApp postEvent:Mouse(browser.window, NSEventTypeLeftMouseUp, start) atStart:YES];
    [NSApp postEvent:Mouse(browser.window, NSEventTypeLeftMouseDragged, start) atStart:YES];
    [NSApp postEvent:Mouse(browser.window, NSEventTypeLeftMouseDragged, right) atStart:YES];
    [button mouseDown:Mouse(browser.window, NSEventTypeLeftMouseDown, start)];
    [center removeObserver:token];
    CHECK(([tabs.webViews isEqual:@[first, last]]));
    [button.menu performActionForItemAtIndex:1];
    CHECK(([tabs.webViews isEqual:@[last, first]]));
    CHECK(browser.webView == first);
    [tabs closeWebViewWithoutConfirmation:last];
}

void VeinTest(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
    TabCloseProbe *probe = [browser featureOfClass:TabCloseProbe.class];
    // Another policy can register before the probe. Temporarily direct its
    // prompt to the probe in this isolated test process only.
    Method policy = NULL;
    IMP original = NULL;
    for (id feature in browser.features) {
        if (![feature conformsToProtocol:@protocol(VeinTabClosePolicy)]) continue;
        if (feature != probe) {
            policy = class_getInstanceMethod([feature class], @selector(confirmCloseWebView:completion:));
            original = method_setImplementation(policy, imp_implementationWithBlock(
                ^(__unused id owner, WKWebView *view, void (^completion)(BOOL)) {
                    [probe confirmCloseWebView:view completion:completion];
                }));
        }
        break;
    }
    WKWebView *first = browser.webView;
    WKWebView *second = [tabs openWithConfiguration:first.configuration background:NO];
    [tabs closeWebView:second];
    [tabs closeWebView:second];
    CHECK(probe.prompts == 1 && probe.answer && browser.webView == second);
    probe.answer(NO);
    CHECK(browser.webView == second && tabs.webViews.count == 2);
    [tabs closeWebView:second];
    CHECK(probe.prompts == 2);
    probe.answer(YES);
    CHECK(browser.webView == first && tabs.webViews.count == 1);

    WKWebView *popup = [tabs openWithConfiguration:first.configuration background:YES];
    [tabs closeWebView:popup];
    CHECK(probe.prompts == 3);
    [tabs closeWebViewWithoutConfirmation:popup];
    probe.answer(YES);
    probe.answer = nil;
    CHECK(browser.webView == first && tabs.webViews.count == 1);
    if (policy) imp_removeBlock(method_setImplementation(policy, original));
    CheckDrag(browser, tabs);

    // Do not keep the background view alive on behalf of the tab strip.
    probe.pending = [NSMutableSet setWithObject:[NSValue valueWithNonretainedObject:first]];
    @autoreleasepool {
        WKWebView *background = [tabs openWithConfiguration:first.configuration background:YES];
        [probe.pending addObject:[NSValue valueWithNonretainedObject:background]];
    }
    VeinTestPass(browser);
    CHECK(!tabs.webViews.count && !probe.pending.count);
}
