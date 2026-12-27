#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// Called only on explicit submission of ordinary terms. Return nil if
// unavailable (the search feature owns provider feedback).
@protocol VeinSearchProvider <NSObject>
- (nullable NSURL *)searchURLForTerms:(NSString *)terms;
@end

@interface VeinNavigation : NSObject <VeinFeature>
// Neither entry point falls back to search. Parsing accepts bare hosts.
+ (nullable NSURL *)URLForAddress:(NSString *)address;
- (BOOL)openURL:(NSURL *)url;

@property(nonatomic, readonly) BOOL canGoBack;
@property(nonatomic, readonly) BOOL canGoForward;
@property(nonatomic, readonly) BOOL canReload;
@property(nonatomic, readonly) BOOL canStop;
- (void)goBack:(nullable id)sender;
- (void)goForward:(nullable id)sender;
- (void)reload:(nullable id)sender;
- (void)stop:(nullable id)sender;
@end

NS_ASSUME_NONNULL_END
