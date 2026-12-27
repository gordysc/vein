#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// The object is the WKWebView receiving a browser navigation command.
// Same-document traversals may not reach the navigation delegate.
FOUNDATION_EXPORT NSNotificationName const VeinNavigationRequested;

// Object is the originating WKWebView. Only trusted input and accepted
// user commands rearm prompts. Navigation alone is not interaction.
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
// For explicit address submissions and Open commands in browser sheets.
// Programmatic loads must use openURL: to preserve download prompt limits.
- (BOOL)submitURL:(NSURL *)url;

// Observable HTTP(S) URL of the selected document, without credentials.
// Excludes pending requests, failed destinations and address field edits.
@property(nonatomic, readonly, nullable) NSURL *visibleDocumentURL;
// History entry matching the committed document's origin and WebKit's URL.
// Callers must also exclude pending loads before following a history change.
- (nullable WKBackForwardListItem *)documentItemForWebView:(WKWebView *)view;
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
