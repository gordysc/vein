#import <WebKit/WebKit.h>

@interface VeinTextField : NSTextField
@end

// Each tab participates directly in AppKit's first-responder chain.
@interface VeinWebView : WKWebView
@end
