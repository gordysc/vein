#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

extern int32_t engine_title_changed(const uint8_t *bytes, size_t length);

// stop: takes effect after the next event. A timer or snapshot callback
// can fire while AppKit is waiting for one, even with no user input.
static void stopEventLoop(void) {
    [NSApp stop:nil];
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                        location:NSZeroPoint modifierFlags:0 timestamp:0
                                    windowNumber:0 context:nil subtype:0 data1:0 data2:0]
             atStart:YES];
}

@interface TitleObserver : NSObject
@property BOOL takingSnapshot;
@property BOOL rendered;
@end

@implementation TitleObserver
- (void)observeValueForKeyPath:(NSString *)path ofObject:(WKWebView *)view
                        change:(NSDictionary *)change context:(void *)context {
    NSData *title = [view.title dataUsingEncoding:NSUTF8StringEncoding];
    if (self.takingSnapshot || !engine_title_changed(title.bytes, title.length)) {
        return;
    }

    self.takingSnapshot = YES;
    [view takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *image, NSError *error) {
        self.rendered = !error && image.size.width > 0 && image.size.height > 0;
        stopEventLoop();
    }];
}
@end

int32_t engine_show(const uint8_t *bytes, size_t length) {
    @autoreleasepool {
        NSString *html = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

        NSRect frame = NSMakeRect(0, 0, 480, 200);
        NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskTitled
                                                        backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed = NO;
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        WKWebView *view = [[WKWebView alloc] initWithFrame:frame configuration:config];
        window.contentView = view;
        [window center];
        [window orderFront:nil];

        TitleObserver *observer = [TitleObserver new];
        [view addObserver:observer forKeyPath:@"title" options:0 context:NULL];
        NSTimer *deadline = [NSTimer scheduledTimerWithTimeInterval:15 repeats:NO block:^(NSTimer * __unused timer) {
            stopEventLoop();
        }];
        [view loadHTMLString:html baseURL:nil];
        [NSApp run];

        [deadline invalidate];
        [view removeObserver:observer forKeyPath:@"title"];
        [view stopLoading];
        BOOL shown = window.visible;
        [window close];
        return shown && observer.rendered && !window.visible;
    }
}
