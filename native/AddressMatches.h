#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const VeinAddressMatchesPreferenceDidChangeNotification;

@interface VeinAddressMatches : NSObject <VeinFeature>
+ (BOOL)enabled;
+ (BOOL)setEnabled:(BOOL)enabled;
- (BOOL)handleCommand:(SEL)command;
@end

NS_ASSUME_NONNULL_END
