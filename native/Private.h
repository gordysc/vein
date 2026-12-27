#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

@interface VeinPrivate : NSObject <VeinFeature>
// Main thread. Joins the current private session, or starts a fresh one.
+ (VeinBrowser *)openWindow;
@end

NS_ASSUME_NONNULL_END
