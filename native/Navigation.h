#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// Called only on explicit submission of ordinary terms. Return nil if
// unavailable (the search feature owns provider feedback).
@protocol VeinSearchProvider <NSObject>
- (nullable NSURL *)searchURLForTerms:(NSString *)terms;
@end

@interface VeinNavigation : NSObject <VeinFeature>
// Neither entry point falls back to search or accepts credentials.
// Bare dotted hosts, localhost and bracketed IPv6 default to HTTPS.
// Use an explicit scheme for single-label names with ports (nas:5000
// is ambiguous with an unsupported scheme).
+ (nullable NSURL *)URLForAddress:(NSString *)address;
- (BOOL)openURL:(NSURL *)url;

// Observable HTTP(S) URL of the selected document, without credentials.
// Excludes pending requests, failed destinations and address field edits.
@property(nonatomic, readonly, nullable) NSURL *visibleDocumentURL;
// True only after an address edit. Focus alone still follows navigation.
@property(nonatomic, readonly) BOOL editing;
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
