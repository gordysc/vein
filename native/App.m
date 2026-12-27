#import "Browser.h"
#import "Links.h"

@interface VeinApp : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) VeinBrowser *browser;
@end

static NSMenu *addMenu(NSString *title) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    [NSApp.mainMenu addItemWithTitle:title action:nil keyEquivalent:@""].submenu = menu;
    return menu;
}

@implementation VeinApp

- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    [VeinLinks openURLs:urls];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSApp.mainMenu = [NSMenu new];
    NSMenu *app = addMenu(@"Vein");
    [app addItemWithTitle:@"Quit Vein" action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenu *file = addMenu(@"File");
    [file addItemWithTitle:@"Open Location…" action:@selector(openLocation:) keyEquivalent:@"l"];
    [file addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];

    NSMenu *edit = addMenu(@"Edit");
    [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

    self.browser = [VeinBrowser new];
    [self.browser showWindow:nil];
    [NSApp activate];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    // Quit bypasses NSWindowDelegate's windowShouldClose:. Honor synchronous
    // vetoes first, then let one feature handle any app-wide confirmation.
    id<VeinFeature> confirmation = nil;
    for (NSWindow *window in sender.windows) {
        if (![window.windowController isKindOfClass:VeinBrowser.class]) continue;
        VeinBrowser *browser = (VeinBrowser *)window.windowController;
        if (!browser.webView) continue; // Already torn down after Close Window.
        for (id<VeinFeature> feature in browser.features) {
            if ([feature respondsToSelector:@selector(applicationShouldTerminate)]) {
                if (!confirmation) confirmation = feature;
            } else if ([feature respondsToSelector:@selector(windowShouldClose)] && ![feature windowShouldClose]) {
                return NSTerminateCancel;
            }
        }
    }
    return confirmation ? [confirmation applicationShouldTerminate] : NSTerminateNow;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return YES;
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
