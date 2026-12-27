#import "Trust.h"

NS_ASSUME_NONNULL_BEGIN

@interface VeinPermissions : NSObject <VeinNavigationObserver, WKUIDelegate, NSMenuItemValidation>
// Main thread, normal profile only. HTTPS origin -> camera/microphone -> BOOL.
// Missing entries mean ask. A read failure returns nil.
+ (nullable NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *)
    decisionsWithError:(NSError **)error;
// Pending or granted in normal windows, including one-time access.
+ (NSSet<NSString *> *)activeOrigins;
// Forget exact origins, or all origins for nil. Also cancel matching prompts
// and stop matching captures in normal windows.
+ (BOOL)resetOrigins:(nullable NSSet<NSString *> *)origins error:(NSError **)error;
- (void)showPermissions:(nullable id)sender;
@end

NS_ASSUME_NONNULL_END
