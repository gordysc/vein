#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

uint8_t vein_run(void) {
    @autoreleasepool {
        if (![NSApplication class] || ![WKWebView class]) {
            return 1;
        }
        puts("Vein loaded AppKit and WebKit.");
        return 0;
    }
}
