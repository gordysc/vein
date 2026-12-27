#import "Trust.h"

NS_ASSUME_NONNULL_BEGIN

// One in-memory list per window. Tab closure cancels an open upload picker,
// but the window keeps its WKDownloads and their controls.
@interface VeinTransfers : NSObject <VeinNavigationObserver, WKUIDelegate>
- (void)showDownloads:(nullable id)sender;
@end

NS_ASSUME_NONNULL_END
