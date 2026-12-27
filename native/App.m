#import "Browser.h"
#import "Links.h"
#import "Profile.h"
#import "Session.h"

@interface VeinApp : NSObject <NSApplicationDelegate>
@property(nonatomic) BOOL finishing;
@end

static NSMenu *addMenu(NSString *title) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    [NSApp.mainMenu addItemWithTitle:title action:nil keyEquivalent:@""].submenu = menu;
    return menu;
}

@implementation VeinApp

- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    // A replacement window could overwrite the just-saved session.
    if (self.finishing) return;
    [VeinLinks openURLs:urls];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    // Keep Quit available until a browser installs its own menu.
    NSApp.mainMenu = [NSMenu new];
    NSMenu *app = addMenu(@"Vein");
    [app addItemWithTitle:@"Quit Vein" action:@selector(terminate:) keyEquivalent:@"q"];

    [VeinBrowser openWindowWithPrivateDataStore:nil];
    [NSApp activate];
}

- (NSApplicationTerminateReply)finishQuit {
    NSTimeInterval grace = [VeinProfile shutdownGrace];
    if (!grace) return NSTerminateNow;
    self.finishing = YES;
    // Run after the approval callback returns, including in AppKit's modal loop.
    [NSRunLoop.mainRunLoop performInModes:@[NSRunLoopCommonModes] block:^{
        @autoreleasepool {
            [VeinSession prepareForQuit];
            for (NSWindow *window in NSApp.windows) {
                if (![window.windowController isKindOfClass:VeinBrowser.class]) continue;
                VeinBrowser *browser = (VeinBrowser *)window.windowController;
                if (browser.webView) [window close];
            }
        }
        NSTimer *timer = [NSTimer timerWithTimeInterval:grace repeats:NO block:^(NSTimer *timer) {
            [NSApp replyToApplicationShouldTerminate:YES];
        }];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    }];
    return NSTerminateLater;
}

- (NSApplicationTerminateReply)checkQuit:(NSApplication *)sender {
    // Quit bypasses NSWindowDelegate's windowShouldClose:. Honor synchronous
    // vetoes first, then let one feature handle any app-wide confirmation.
    id<VeinFeature> confirmation = nil;
    for (NSWindow *window in sender.windows) {
        if (![window.windowController isKindOfClass:VeinBrowser.class]) continue;
        VeinBrowser *browser = (VeinBrowser *)window.windowController;
        if (!browser.webView) continue; // Already torn down after Close Window.
        for (id<VeinFeature> feature in browser.features) {
            if ([feature respondsToSelector:@selector(confirmQuit:)]) {
                if (!confirmation) confirmation = feature;
            } else if ([feature respondsToSelector:@selector(windowShouldClose)] && ![feature windowShouldClose]) {
                return NSTerminateCancel;
            }
        }
    }
    if (!confirmation) return NSTerminateNow;
    return [confirmation confirmQuit:^(BOOL allow) {
        if (allow && [self finishQuit] == NSTerminateLater) return;
        [NSApp replyToApplicationShouldTerminate:allow];
    }];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (self.finishing) return NSTerminateLater;
    // Don't retain web views in the validation pool through the modal quit loop.
    @autoreleasepool {
        NSApplicationTerminateReply decision = [self checkQuit:sender];
        if (decision != NSTerminateNow) return decision;
    }
    return [self finishQuit];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return !self.finishing;
}

@end

uint8_t vein_run(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) VeinApp *delegate = [VeinApp new];
        app.delegate = delegate;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app run];
        return 0;
    }
}
