#import "Trust.h"

NS_ASSUME_NONNULL_BEGIN

@interface VeinHistory : NSObject <VeinNavigationObserver>
- (void)showHistory:(nullable id)sender;

// Main thread. Clears visits across normal windows and refreshes open lists.
// Session recovery and bookmarks are separate profile records.
+ (BOOL)clearHistoryWithError:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
