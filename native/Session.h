#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// Main thread. Fresh start by default. Interrupted sessions always require
// confirmation, regardless of this preference.
FOUNDATION_EXPORT NSNotificationName const VeinStartupPreferenceDidChangeNotification;

@interface VeinSession : NSObject <VeinFeature>
+ (void)prepareForQuit;
+ (BOOL)restoreOnStartup:(NSError **)error;
+ (BOOL)setRestoreOnStartup:(BOOL)restore error:(NSError **)error;

@property(nonatomic, readonly) BOOL canReopenClosedTab;
- (void)reopenClosedTab:(nullable id)sender;

// All normal windows. Only subsequent navigations can add new records.
- (BOOL)clearRecoveryData:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
