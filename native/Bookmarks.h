#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

@interface VeinBookmarks : NSObject <VeinFeature, NSMenuItemValidation>
- (void)bookmarkPage:(nullable id)sender;
- (void)showBookmarks:(nullable id)sender;
@end

NS_ASSUME_NONNULL_END
