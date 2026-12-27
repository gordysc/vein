#import "TestApp.h"
#import "Private.h"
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

// Hold just outside the clip view. No further mouse motion should be
// necessary to reach the end, even if several tabs are off screen.
static void DragToEdge(NSButton *button, BOOL right, CGFloat leftLimit) {
    NSWindow *window = button.window;
    NSView *tab = button.superview;
    NSView *strip = tab.superview;
    NSPoint start = [button convertPoint:NSMakePoint(70, 10) toView:nil];
    CGFloat grab = [tab convertPoint:start fromView:nil].x;
    NSRect visible = [strip convertRect:strip.visibleRect toView:nil];
    NSPoint edge = NSMakePoint(right ? NSMaxX(visible) + 4 : NSMinX(visible) - 4, start.y);
    CHECK(NSPointInRect(start, visible));
    NSTimeInterval down = NSProcessInfo.processInfo.systemUptime;
    CGFloat initialLeft = NSMinX(strip.visibleRect);
    __block BOOL followed = NO;
    NSTimer *release = [NSTimer timerWithTimeInterval:0.02 repeats:YES block:^(NSTimer *timer) {
        // After the strip moves, check every sample where the grabbed tab
        // fits within its group. A full tab margin at both ends left only
        // a few frames to observe on a strip with two pinned tabs.
        CGFloat left = NSMinX(strip.visibleRect);
        CGFloat target = [strip convertPoint:edge fromView:nil].x - grab;
        if ((right ? left > initialLeft : left < initialLeft) &&
            target >= leftLimit && target + NSWidth(tab.bounds) <= NSMaxX(strip.bounds)) {
            CHECK(fabs([tab convertPoint:edge fromView:nil].x - grab) < 1);
            followed = YES;
        }
        BOOL end = right ? NSMaxX(strip.visibleRect) >= NSMaxX(strip.bounds) :
                           NSMinX(strip.visibleRect) <= leftLimit;
        if (!end && NSProcessInfo.processInfo.systemUptime - down < 3) return;
        [timer invalidate];
        [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseUp, edge) atStart:YES];
    }];
    [NSRunLoop.mainRunLoop addTimer:release forMode:NSEventTrackingRunLoopMode];
    [NSRunLoop.mainRunLoop addTimer:release forMode:NSDefaultRunLoopMode];
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseDragged, edge) atStart:YES];
    [button mouseDown:Mouse(window, NSEventTypeLeftMouseDown, start)];
    [release invalidate];
    if (right ? NSMaxX(strip.visibleRect) != NSMaxX(strip.bounds) : NSMinX(strip.visibleRect) != leftLimit) {
        fprintf(stderr, "Tab drag %s after %.3fs: visible %.1f..%.1f of %.1f points\n",
                right ? "right" : "left", NSProcessInfo.processInfo.systemUptime - down,
                NSMinX(strip.visibleRect), NSMaxX(strip.visibleRect), NSWidth(strip.bounds));
        exit(1);
    }
    CHECK(followed);
    CHECK(NSContainsRect(strip.visibleRect, tab.frame));
}

static void CancelDrag(VeinBrowser *browser, VeinTabs *tabs, BOOL closeSelected) {
    NSWindow *window = browser.window;
    [browser focusAddress];
    NSText *editor = browser.addressField.currentEditor;
    [editor insertText:@"unsent draft"];
    NSString *draft = [editor.string copy];
    NSArray *order = tabs.webViews;
    // Keep the original selection offscreen. Its replacement should be
    // revealed only when the selected page itself disappears.
    NSUInteger closing = closeSelected ? 0 : 1;
    NSUInteger destination = closeSelected ? 2 : 1;
    WKWebView *background = order[destination + 2];
    NSView *tab = [tabs accessoriesForWebView:background].superview;
    NSButton *button = (NSButton *)tab.subviews.firstObject;
    NSView *strip = tab.superview;
    [strip scrollPoint:NSMakePoint(destination * NSWidth(tab.bounds), 0)];
    NSPoint start = [button convertPoint:NSMakePoint(50, 10) toView:nil];
    NSPoint left = NSMakePoint(start.x - 2 * NSWidth(tab.bounds), start.y);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    id token = [center addObserverForName:@"VeinTabsDidChange" object:tabs queue:nil
                              usingBlock:^(__unused NSNotification *note) {
        if (tabs.webViews[destination] == background) {
            [tabs closeWebViewWithoutConfirmation:order[closing]];
        }
    }];
    NSEvent *escape = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
        characters:@"\e" charactersIgnoringModifiers:@"\e" isARepeat:NO keyCode:53];
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseUp, left) atStart:YES];
    [NSApp postEvent:escape atStart:YES];
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseDragged, left) atStart:YES];
    [button mouseDown:Mouse(window, NSEventTypeLeftMouseDown, start)];
    [center removeObserver:token];
    NSMutableArray *expected = [order mutableCopy];
    [expected removeObjectAtIndex:closing];
    CHECK([tabs.webViews isEqual:expected]);
    if (closeSelected) {
        CHECK(browser.webView == order[1]);
        NSView *replacement = [tabs accessoriesForWebView:browser.webView].superview;
        CHECK(NSContainsRect(strip.visibleRect, replacement.frame));
        return;
    }
    CHECK(browser.webView == order.firstObject && window.firstResponder == editor);
    CHECK([editor.string isEqual:draft]);
    CHECK(NSMinX(strip.visibleRect) == NSWidth(tab.bounds));
}

static void DropBackground(VeinBrowser *browser, VeinTabs *tabs) {
    NSWindow *window = browser.window;
    NSArray *order = tabs.webViews;
    WKWebView *background = order[4];
    NSView *tab = [tabs accessoriesForWebView:background].superview;
    NSButton *button = (NSButton *)tab.subviews.firstObject;
    NSView *strip = tab.superview;
    CGFloat offset = 3 * NSWidth(tab.bounds);
    [strip scrollPoint:NSMakePoint(offset, 0)];
    CHECK(browser.webView == order.firstObject && NSMinX(strip.visibleRect) == offset);
    NSPoint start = [button convertPoint:NSMakePoint(70, 10) toView:nil];
    NSPoint drop = NSMakePoint(start.x - NSWidth(tab.bounds), start.y);
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseUp, drop) atStart:YES];
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseDragged, drop) atStart:YES];
    [button mouseDown:Mouse(window, NSEventTypeLeftMouseDown, start)];
    CHECK(tabs.webViews[3] == background && browser.webView == background);
    // Revealing the previous selection first would jump to the opposite edge.
    CHECK(NSMinX(strip.visibleRect) == offset);
    CHECK(NSPointInRect([tab convertPoint:drop fromView:nil], tab.bounds));
    [tabs selectWebView:order.firstObject];

    // A close during tracking must never redirect the drop to a neighbor.
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    id token = [center addObserverForName:@"VeinTabsDidChange" object:tabs queue:nil
                              usingBlock:^(__unused NSNotification *note) {
        [tabs closeWebViewWithoutConfirmation:background];
    }];
    [strip scrollPoint:NSMakePoint(offset, 0)];
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseUp, start) atStart:YES];
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseDragged, start) atStart:YES];
    [button mouseDown:Mouse(window, NSEventTypeLeftMouseDown, drop)];
    [center removeObserver:token];
    NSMutableArray *remaining = [order mutableCopy];
    [remaining removeObject:background];
    CHECK([tabs.webViews isEqual:remaining] && browser.webView == order.firstObject);
}

static void CheckOverflow(VeinBrowser *browser, VeinTabs *tabs) {
    NSWindow *window = browser.window;
    [window setContentSize:window.contentMinSize];
    WKWebView *first = browser.webView;
    NSStackView *accessories = [tabs accessoriesForWebView:first];
    NSView *tab = accessories.superview;
    NSButton *button = (NSButton *)tab.subviews.firstObject;
    for (int i = 0; i < 6; ++i) [tabs openWithConfiguration:first.configuration background:YES];
    [window.contentView layoutSubtreeIfNeeded];
    NSView *strip = tab.superview;
    CHECK(NSWidth(strip.bounds) > 2 * NSWidth(strip.visibleRect));
    NSArray *original = tabs.webViews;
    DragToEdge(button, YES, 0);
    CHECK(tabs.webViews.lastObject == first);

    // Release over a different slot than the last drag sample, with
    // the strip still scrolled. Both menu directions must still work.
    NSPoint start = [button convertPoint:NSMakePoint(70, 10) toView:nil];
    NSPoint near = NSMakePoint(start.x - NSWidth(tab.bounds), start.y);
    NSPoint drop = NSMakePoint(start.x - 1.6 * NSWidth(tab.bounds), start.y);
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseUp, drop) atStart:YES];
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseDragged, near) atStart:YES];
    [button mouseDown:Mouse(window, NSEventTypeLeftMouseDown, start)];
    CHECK(tabs.webViews[4] == first);
    [button.menu performActionForItemAtIndex:1];
    CHECK(tabs.webViews[5] == first);
    [button.menu performActionForItemAtIndex:0];
    CHECK(tabs.webViews[4] == first);
    [button.menu performActionForItemAtIndex:1];
    [button.menu performActionForItemAtIndex:1];
    CHECK(tabs.webViews.lastObject == first);
    DragToEdge(button, NO, 0);
    CHECK([tabs.webViews isEqual:original]);
    CHECK(browser.webView == first && [tabs accessoriesForWebView:first] == accessories);
    // A drag past the boundary must stop at the last pinned slot.
    [tabs setPinned:YES forWebView:first];
    [tabs setPinned:YES forWebView:original[1]];
    start = [button convertPoint:NSMakePoint(40, 10) toView:nil];
    drop = NSMakePoint(start.x + 3 * NSWidth(tab.bounds), start.y);
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseUp, drop) atStart:YES];
    [NSApp postEvent:Mouse(window, NSEventTypeLeftMouseDragged, drop) atStart:YES];
    [button mouseDown:Mouse(window, NSEventTypeLeftMouseDown, start)];
    CHECK(tabs.webViews[1] == first && tabs.webViews.firstObject == original[1]);
    WKWebView *last = original.lastObject;
    [tabs selectWebView:last];
    NSButton *lastButton = (NSButton *)[tabs accessoriesForWebView:last].superview.subviews.firstObject;
    DragToEdge(lastButton, NO, 2 * NSWidth(tab.bounds));
    CHECK(tabs.webViews[2] == last && tabs.webViews[1] == first);
    [tabs moveWebView:last toIndex:original.count - 1];
    [tabs selectWebView:first];
    [tabs setPinned:NO forWebView:original[1]];
    [tabs setPinned:NO forWebView:first];
    CHECK([tabs.webViews isEqual:original]);
    CancelDrag(browser, tabs, NO);
    WKWebView *popup = [tabs openWithConfiguration:first.configuration background:NO];
    [tabs moveWebView:popup toIndex:0];
    [window.contentView layoutSubtreeIfNeeded];
    CancelDrag(browser, tabs, YES);
    DropBackground(browser, tabs);
    for (WKWebView *view in original) if (view != first) [tabs closeWebViewWithoutConfirmation:view];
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

static void WaitUntil(int line, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (YES) {
        BOOL done;
        @autoreleasepool {
            done = ready();
        }
        if (done) return;
        if (deadline.timeIntervalSinceNow < 0) {
            fprintf(stderr, "Tab lifecycle wait timed out on line %d\n", line);
            exit(1);
        }
        @autoreleasepool {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    }
}

static NSUInteger LiveCount(NSHashTable *table) {
    @autoreleasepool {
        NSUInteger count = 0;
        for (id obj in table) {
            if (obj) count++;
        }
        return count;
    }
}

static void CheckConfigurationLifecycle(VeinBrowser *browser, VeinTabs *tabs) {
    WKUserContentController *shared = browser.webView.configuration.userContentController;
    CHECK(shared && shared.userScripts.count >= 2);

    // Regular tabs reuse one shared userContentController and leak neither
    // controllers nor closed web views.
    NSHashTable *controllers = [NSHashTable weakObjectsHashTable];
    NSHashTable *closedViews = [NSHashTable weakObjectsHashTable];
    [controllers addObject:shared];
    for (int i = 0; i < 16; i++) {
        @autoreleasepool {
            WKWebView *tab = [tabs openRequest:nil background:YES];
            CHECK(tab.configuration.userContentController == shared);
            [controllers addObject:tab.configuration.userContentController];
            [closedViews addObject:tab];
            [tabs closeWebViewWithoutConfirmation:tab];
        }
    }
    WaitUntil(__LINE__, ^BOOL { return LiveCount(closedViews) == 0 && LiveCount(controllers) == 1; });
    CHECK(shared.userScripts.count >= 2);

    // A non-shared configuration with its own script handler cleans up on close
    // without stripping handlers from the shared controller.
    __weak WKUserContentController *customController = nil;
    __weak WKWebView *customView = nil;
    @autoreleasepool {
        WKWebViewConfiguration *custom = [WKWebViewConfiguration new];
        custom.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        WKContentWorld *world = [WKContentWorld worldWithName:@"org.gordysc.vein.lifecycle.test"];
        VeinScriptHandler *handler = [[VeinScriptHandler alloc] initWithFeatureClass:NSClassFromString(@"VeinContexts")];
        [custom.userContentController addScriptMessageHandler:handler contentWorld:world name:@"lifecycleTest"];
        customController = custom.userContentController;
        WKWebView *popup = [tabs openWithConfiguration:custom background:YES];
        customView = popup;
        [tabs closeWebViewWithoutConfirmation:popup];
    }
    WaitUntil(__LINE__, ^BOOL { return !customView && !customController; });
    CHECK(shared.userScripts.count >= 2);

    // Private windows share one isolated controller per session and release it
    // when the last private window closes.
    __weak VeinBrowser *weakFirstPrivate = nil;
    __weak VeinBrowser *weakSecondPrivate = nil;
    __weak WKWebView *weakPrivateView = nil;
    __weak WKUserContentController *weakPrivateController = nil;
    @autoreleasepool {
        VeinBrowser *firstPrivate = [VeinPrivate openWindow];
        VeinBrowser *secondPrivate = [VeinPrivate openWindow];
        weakFirstPrivate = firstPrivate;
        weakSecondPrivate = secondPrivate;
        weakPrivateView = firstPrivate.webView;
        WKUserContentController *privateController = firstPrivate.webView.configuration.userContentController;
        weakPrivateController = privateController;
        CHECK(privateController && privateController != shared);
        CHECK(secondPrivate.webView.configuration.userContentController == privateController);
        CHECK(firstPrivate.webView.configuration.websiteDataStore == secondPrivate.webView.configuration.websiteDataStore);
        CHECK(privateController.userScripts.count >= 2);

        [firstPrivate.window close];
        // Second private window still owns the active session controller.
        CHECK(privateController.userScripts.count >= 2);
        [secondPrivate.window close];
    }
    WaitUntil(__LINE__, ^BOOL {
        return !weakFirstPrivate && !weakSecondPrivate && !weakPrivateView && !weakPrivateController;
    });
    CHECK(shared.userScripts.count >= 2);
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
    CheckOverflow(browser, tabs);
    CheckConfigurationLifecycle(browser, tabs);

    // Do not keep the background view alive on behalf of the tab strip.
    probe.pending = [NSMutableSet setWithObject:[NSValue valueWithNonretainedObject:first]];
    @autoreleasepool {
        WKWebView *background = [tabs openWithConfiguration:first.configuration background:YES];
        [probe.pending addObject:[NSValue valueWithNonretainedObject:background]];
    }
    VeinTestPass(browser);
    CHECK(!tabs.webViews.count && !probe.pending.count);
}
