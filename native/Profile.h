#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// One profile for all normal windows. Tests must launch with HOME and
// CFFIXED_USER_HOME set to the same fresh temporary directory. Reuse that
// directory across launches to exercise persistence.
@interface VeinProfile : NSObject <VeinFeature>
+ (NSTimeInterval)shutdownGrace;

// Main thread. Use feature-prefixed keys and property list values. A missing
// key returns nil without an error. Reads return immutable snapshots.
// Passing nil removes the key. Failed writes leave committed values intact.
+ (nullable id)objectForKey:(NSString *)key error:(NSError **)error;
+ (BOOL)setObject:(nullable id)value forKey:(NSString *)key error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
