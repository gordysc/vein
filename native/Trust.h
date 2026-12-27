#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// Implement on a registered feature. VeinTrust remains the sole delegate.
// It forwards the standard WKNavigationDelegate didStartProvisional,
// didReceiveServerRedirect, didCommit, didFinish, didFailProvisional,
// didFail, webViewWebContentProcessDidTerminate and both didBecomeDownload
// callbacks, including cancellations and certificate errors. Other delegate
// methods (especially authentication and policy decisions) are not forwarded.
@protocol VeinNavigationObserver <VeinFeature, WKNavigationDelegate>
@optional
// Only for allowed web actions, including nil targetFrame. YES cancels the
// original action. Unhandled new windows continue to the WKUIDelegate.
- (BOOL)webView:(WKWebView *)view handleModifiedClick:(WKNavigationAction *)action;
// External requests are always cancelled in WebKit.
- (void)requestExternalURL:(NSURL *)url fromFrame:(WKFrameInfo *)frame inWebView:(WKWebView *)view;
// Main-frame actions reaching confirmation, including immediate decisions.
// Each is followed by either willAllow or didCancel for the same action.
- (void)webView:(WKWebView *)view willDecideNavigationAction:(WKNavigationAction *)action;
- (void)webView:(WKWebView *)view didCancelNavigationAction:(WKNavigationAction *)action;
// One owner. Call completion exactly once, on the main thread.
- (void)webView:(WKWebView *)view confirmNavigation:(WKNavigationAction *)action
     completion:(void (^)(BOOL allow))completion;
// Main-frame actions only, after confirmation and before WebKit proceeds.
- (void)webView:(WKWebView *)view willAllowNavigationAction:(WKNavigationAction *)action;
// Only web URLs and generated (blob/data) downloads reach these hooks.
// Returning YES requests a WKDownload, never a new top-level document.
- (BOOL)webView:(WKWebView *)view shouldDownloadAction:(WKNavigationAction *)action;
- (BOOL)webView:(WKWebView *)view shouldDownloadResponse:(WKNavigationResponse *)response;
@end

@interface VeinTrust : NSObject <VeinFeature, WKNavigationDelegate>
// Last top-level HTTP(S) commit, without credentials. Nil for local pages.
// Same-document changes do not produce a new commit in WebKit.
- (nullable NSURL *)committedURLForWebView:(WKWebView *)view;
+ (BOOL)isWebURL:(nullable NSURL *)url;
+ (BOOL)isCertificateError:(NSError *)error;
@end

NS_ASSUME_NONNULL_END
