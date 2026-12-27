#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

@interface VeinClearData : NSObject <VeinFeature, NSMenuItemValidation>
// Presents a sheet on the browser window. Available in normal windows only.
- (void)showClearData:(nullable id)sender;
@end

NS_ASSUME_NONNULL_END
