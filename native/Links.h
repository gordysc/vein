#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

@interface VeinLinks : NSObject <VeinFeature>
// AppKit can deliver the first batch before applicationDidFinishLaunching:.
+ (void)openURLs:(NSArray<NSURL *> *)urls;
- (BOOL)hasPendingExternalURLs;
@end

NS_ASSUME_NONNULL_END
