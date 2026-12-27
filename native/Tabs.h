#import "Browser.h"

NS_ASSUME_NONNULL_BEGIN

// Optional feature supplied by the owner of unsaved-form prompts.
@protocol VeinTabClosePolicy <VeinFeature>
- (void)confirmCloseWebView:(WKWebView *)view completion:(void (^)(BOOL allow))completion;
@end

// One tab per live web view. Get this feature with -featureOfClass:.
// browser.webView is the selection. Observe didShowWebView: for selection
// and willCloseWebView: for individual tab teardown.
@interface VeinTabs : NSObject <VeinFeature>
// Snapshot in strip order, including the selected tab.
@property(nonatomic, readonly, copy) NSArray<WKWebView *> *webViews;
@property(nonatomic, readonly) NSUInteger tabCount;
@property(nonatomic, readonly) BOOL dragging;
- (nullable WKWebView *)webViewAtIndex:(NSUInteger)index;
- (BOOL)containsWebView:(WKWebView *)view;
- (NSString *)titleForWebView:(WKWebView *)view;

// Install validated session destinations without navigating. Reuse the
// empty startup tab for the first address when available. Select afterward.
- (NSArray<WKWebView *> *)restoreURLs:(NSArray<NSURL *> *)urls
                         pinnedCount:(NSUInteger)count reusing:(nullable WKWebView *)initial;

// Pins form a prefix of the strip. Pin at its end, unpin immediately
// after it. Neither operation changes the selected view.
@property(nonatomic, readonly) NSUInteger pinnedCount;
- (BOOL)isPinnedWebView:(WKWebView *)view;
- (void)setPinned:(BOOL)pinned forWebView:(WKWebView *)view;

// A nil request opens the start page. A foreground start page focuses
// the address field. A background tab leaves selection and focus alone.
- (WKWebView *)openRequest:(nullable NSURLRequest *)request background:(BOOL)background;

// For WKUIDelegate. Returns a configured, unloaded tab for WebKit to load.
- (WKWebView *)openWithConfiguration:(WKWebViewConfiguration *)configuration
                          background:(BOOL)background;

// Unknown views and out-of-bounds destinations are ignored. Index is the
// final zero-based position, clamped to the tab's group. Moving within
// the strip preserves the selected view.
- (void)selectWebView:(WKWebView *)view;
- (void)moveWebView:(WKWebView *)view toIndex:(NSUInteger)index;
// Select the same live view in another regular window. Nil creates one.
// Returns NO if either end is unavailable or a prompt/capture owns the view.
- (BOOL)moveWebView:(WKWebView *)view toBrowser:(nullable VeinBrowser *)destination;
- (void)closeWebView:(WKWebView *)view;
// For a popup that WebKit has already closed.
- (void)closeWebViewWithoutConfirmation:(WKWebView *)view;

// Optional trailing controls for each tab, available after insertion.
// Listen for VeinTabsDidChangeNotification to discover new tabs.
- (nullable NSStackView *)accessoriesForWebView:(WKWebView *)view;
@end

// Object is the VeinTabs instance. Posted after insertion, move, close,
// pin change or a change to a saved destination.
FOUNDATION_EXPORT NSNotificationName const VeinTabsDidChangeNotification;
// Object is the VeinTabs instance. Posted when an interactive tab drag ends.
FOUNDATION_EXPORT NSNotificationName const VeinTabsDidEndDraggingNotification;

NS_ASSUME_NONNULL_END
