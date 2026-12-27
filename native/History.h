#import "Trust.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const VeinHistoryDidChangeNotification;

@interface VeinHistory : NSObject <VeinNavigationObserver>
- (void)showHistory:(nullable id)sender;

// Most recent first. Return NO to stop.
+ (void)enumerateMatchesForQuery:(NSString *)query
                      usingBlock:(BOOL (^)(NSString *title, NSURL *url))block;

// History retains the 1,000 most recent visits. Clear on the main thread
// to refresh all open lists and discard tracking for outstanding loads.
// Session recovery and bookmarks are separate profile records.
+ (BOOL)clearHistoryWithError:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
