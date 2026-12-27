#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// One UI delegate per browser. Permission and file picker features implement
// the corresponding WKUIDelegate methods themselves as VeinFeatures. Contexts
// forwards to the first responder in browser.features and denies if absent.
@interface VeinContexts : NSObject <VeinFeature, WKUIDelegate>
// Changes whenever another form becomes dirty in any window.
+ (NSUInteger)editGeneration;
// Navigation policy cancels the WebKit navigation before handing off here.
- (void)requestExternalURL:(NSURL *)url
                fromFrame:(WKFrameInfo *)frame
                inWebView:(WKWebView *)view;
@end

NS_ASSUME_NONNULL_END
