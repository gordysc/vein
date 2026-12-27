#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// Object is the window's VeinBookmarks with its new snapshot installed.
FOUNDATION_EXPORT NSNotificationName const VeinBookmarksDidReloadNotification;

@interface VeinBookmarks : NSObject <VeinFeature, NSMenuItemValidation>
- (void)bookmarkPage:(nullable id)sender;
- (void)showBookmarks:(nullable id)sender;

// Only openable pages, in collection order. Return NO to stop.
- (void)enumerateMatchesForQuery:(NSString *)query
                      usingBlock:(BOOL (^)(NSString *title, NSURL *url))block;
@end

NS_ASSUME_NONNULL_END
