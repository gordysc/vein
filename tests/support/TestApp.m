#import "TestApp.h"

@interface VeinTestRunner : NSObject
@end

@implementation VeinTestRunner
+ (void)load {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(launched:)
                                              name:NSApplicationDidFinishLaunchingNotification object:nil];
}

+ (void)launched:(NSNotification *)notification {
    [NSTimer scheduledTimerWithTimeInterval:0 repeats:NO block:^(__unused NSTimer *timer) {
        for (NSWindow *window in NSApp.windows) {
            if ([window.windowController isKindOfClass:VeinBrowser.class]) {
                VeinTest((VeinBrowser *)window.windowController);
                return;
            }
        }
        fprintf(stderr, "No Vein window after launch\n");
        exit(1);
    }];
}
@end

void VeinTestMarkPassed(void) {
    NSString *marker = NSProcessInfo.processInfo.environment[@"VEIN_TEST_MARKER"];
    if (![NSFileManager.defaultManager createFileAtPath:marker contents:nil attributes:nil]) exit(1);
}

void VeinTestPass(VeinBrowser *browser) {
    VeinTestMarkPassed();
    [browser.window performClose:nil];
}
