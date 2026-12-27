#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// The object is the WKWebView receiving a browser navigation command.
// Same-document traversals may not reach the navigation delegate.
FOUNDATION_EXPORT NSNotificationName const VeinNavigationRequested;

// Object is the originating WKWebView. Only trusted input and successful
// address submissions rearm prompts. Navigation alone is not interaction.
FOUNDATION_EXPORT NSNotificationName const VeinUserInteraction;

@protocol VeinSearchProvider <NSObject>
// Called only on explicit submission of ordinary terms. Return nil if
// unavailable (the search feature owns provider feedback).
- (nullable NSURL *)searchURLForTerms:(NSString *)terms;
@optional
// Feedback only. Rejected addresses are never passed to the provider.
- (void)showInvalidAddressMessage;
@end

@interface VeinNavigation : NSObject <VeinFeature>
// Neither entry point falls back to search or accepts credentials.
// Bare dotted hosts, localhost and bracketed IPv6 default to HTTPS.
// Use an explicit scheme for single-label names with ports (nas:5000
// is ambiguous with an unsupported scheme).
+ (nullable NSURL *)URLForAddress:(NSString *)address;
- (BOOL)openURL:(NSURL *)url;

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
