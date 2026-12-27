#import "Browser.h"
#import "Contexts.h"
#import "Links.h"
#import "Profile.h"
#import "Session.h"
#import "Transfers.h"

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

    [VeinBrowser openRegularWindow];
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
            for (VeinBrowser *browser in VeinBrowser.openBrowsers) {
                [browser.window close];
            }
        }
        NSTimer *timer = [NSTimer timerWithTimeInterval:grace repeats:NO block:^(NSTimer *timer) {
            [NSApp replyToApplicationShouldTerminate:YES];
        }];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    }];
    return NSTerminateLater;
}

- (void)replyToQuit:(BOOL)allow {
    if (allow && [self finishQuit] == NSTerminateLater) return;
    [NSApp replyToApplicationShouldTerminate:allow];
}

- (BOOL)canContinueQuit:(NSUInteger)generation {
    // A sheet belongs to one window. Other windows can acquire edits
    // or start operations that must finish before the app can quit.
    if (generation != VeinContexts.editGeneration) return NO;
    for (VeinBrowser *browser in VeinBrowser.openBrowsers) {
        if (!browser.allowsClose) return NO;
    }
    return YES;
}

- (NSApplicationTerminateReply)checkDownloads:(NSUInteger)generation {
    return [VeinTransfers confirmClosing:VeinBrowser.openBrowsers quitting:YES reply:^(BOOL allow) {
        [self replyToQuit:allow && [self canContinueQuit:generation]];
    }];
}

- (NSApplicationTerminateReply)checkQuit:(NSApplication *)sender {
    // Quit bypasses NSWindowDelegate's windowShouldClose:. Honor synchronous
    // vetoes first, then let one feature handle any app-wide confirmation.
    id<VeinFeature> confirmation = nil;
    for (VeinBrowser *browser in VeinBrowser.openBrowsers) {
        if (!browser.allowsClose) return NSTerminateCancel;
        for (id<VeinFeature> feature in browser.features) {
            if ([feature respondsToSelector:@selector(confirmQuit:)]) {
                if (!confirmation) confirmation = feature;
            }
        }
    }
    NSUInteger generation = VeinContexts.editGeneration;
    if (!confirmation) return [self checkDownloads:generation];
    NSApplicationTerminateReply decision = [confirmation confirmQuit:^(BOOL allow) {
        // Let the edit sheet detach before presenting another sheet, even
        // inside AppKit's modal termination loop.
        [NSRunLoop.mainRunLoop performInModes:@[NSRunLoopCommonModes] block:^{
            NSApplicationTerminateReply next = allow && [self canContinueQuit:generation]
                ? [self checkDownloads:generation] : NSTerminateCancel;
            if (next != NSTerminateLater) [self replyToQuit:next == NSTerminateNow];
        }];
    }];
    return decision == NSTerminateNow ? [self checkDownloads:generation] : decision;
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
