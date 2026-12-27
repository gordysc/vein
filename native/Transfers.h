#import "Trust.h"

NS_ASSUME_NONNULL_BEGIN

// One in-memory list per window. Tab closure cancels an open upload picker,
// but the window keeps its WKDownloads and their controls.
@interface VeinTransfers : NSObject <VeinNavigationObserver, WKUIDelegate>
- (void)showDownloads:(nullable id)sender;
// Defer a save picker while a form or download warning owns the window.
@property(nonatomic) BOOL confirmingClose;
// Ask last, after form and feature decisions. Approval never stops a transfer.
// Only window teardown or application termination commits the cancellation.
+ (NSApplicationTerminateReply)confirmClosing:(NSArray<VeinBrowser *> *)browsers
                                    quitting:(BOOL)quitting reply:(void (^)(BOOL))reply;
@end

NS_ASSUME_NONNULL_END
