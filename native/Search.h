#import "Navigation.h"

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const VeinSearchProviderDidChangeNotification;

@interface VeinSearch : NSObject <VeinFeature, VeinSearchProvider>
// Main thread, shared across windows. The notification follows a successful save.
+ (NSArray<NSString *> *)providerIdentifiers;
+ (NSString *)providerIdentifier;
// Missing defaults to Google. An unreadable or invalid value returns off and an error.
+ (NSString *)providerIdentifierWithError:(NSError **)error;
+ (nullable NSString *)titleForProviderIdentifier:(NSString *)identifier;
+ (BOOL)setProviderIdentifier:(NSString *)identifier error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
