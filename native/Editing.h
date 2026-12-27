#import <WebKit/WebKit.h>

@interface VeinTextField : NSTextField
@end

@interface VeinSearchField : NSSearchField
@end

// Each tab participates directly in AppKit's first-responder chain.
@class VeinBrowser;
@interface VeinWebView : WKWebView
@property(nonatomic, weak) VeinBrowser *browser;
@end
