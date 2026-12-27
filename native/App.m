#import "Browser.h"

@interface VeinApp : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) VeinBrowser *browser;
@end

static NSMenu *addMenu(NSString *title) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    [NSApp.mainMenu addItemWithTitle:title action:nil keyEquivalent:@""].submenu = menu;
    return menu;
}

@implementation VeinApp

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
    [self.browser focusAddress];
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
