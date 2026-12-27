#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

@protocol VeinFeature;

// Posted on the main thread after the live window list or its order changes.
extern NSNotificationName const VeinOpenBrowsersDidChangeNotification;

@interface VeinBrowser : NSWindowController
+ (instancetype)openRegularWindow;
// Main-thread snapshots in most-recently-active order. Includes minimized
// windows, excludes browsers still initializing or already tearing down.
+ (NSArray<VeinBrowser *> *)openBrowsers;
+ (NSArray<VeinBrowser *> *)regularWindows;

// Main thread. Pass nil for a normal window. VeinPrivate supplies the shared
// ephemeral store for private windows before any features are constructed.
+ (instancetype)openWindowWithPrivateDataStore:(nullable WKWebsiteDataStore *)store;
// Main thread. Drop any cached configuration for an ended private store
// and release its script message handlers.
+ (void)discardConfigurationForDataStore:(nullable WKWebsiteDataStore *)store;
@property(nonatomic, readonly) BOOL privateBrowsing;
@property(nonatomic, readonly) NSArray<id<VeinFeature>> *features;
// Nil before the first view is shown and during teardown.
@property(nonatomic, readonly, nullable) WKWebView *webView;
@property(nonatomic, readonly) NSTextField *addressField;
@property(nonatomic, readonly) NSStackView *leadingControls;
@property(nonatomic, readonly) NSStackView *trailingControls;
@property(nonatomic, readonly) NSStackView *topRows;
@property(nonatomic, readonly) NSStackView *bottomRows;

+ (void)registerFeature:(Class<VeinFeature>)feature;
- (void)focusAddress;
// Recheck synchronous vetoes after a sheet, without repeating form prompts.
- (BOOL)allowsClose;
// Explicit browser commands only, never page requests or redirects.
- (void)prepareForNavigationCommand;
- (nullable id)featureOfClass:(Class)featureClass;
- (WKWebView *)newWebView;
- (WKWebView *)newWebViewWithConfiguration:(WKWebViewConfiguration *)configuration;
- (void)showWebView:(WKWebView *)view;
- (void)closeWebView:(WKWebView *)view;
// For VeinTabs. The synchronous update installs the tab in its new strip
// and selects it after all per-view state has changed hands.
- (BOOL)canTransferWebView:(WKWebView *)view;
- (BOOL)transferWebView:(WKWebView *)view toBrowser:(VeinBrowser *)destination
             updateTabs:(dispatch_block_t)update;
- (void)loadStartPage:(WKWebView *)view;
- (BOOL)isStartPage:(nullable NSURL *)url;
@end

// One instance per window. Keep the browser weak. All callbacks run on the
// main thread. Features can retain background views and show them again.
@protocol VeinFeature <NSObject>
- (instancetype)initWithBrowser:(VeinBrowser *)browser;
@optional
- (void)configureWebViewConfiguration:(WKWebViewConfiguration *)configuration;
- (void)configureWebView:(WKWebView *)view;
- (void)willHideWebView:(WKWebView *)view;
- (void)didShowWebView:(WKWebView *)view;
- (void)willCloseWebView:(WKWebView *)view;
// A move runs neither configureWebView: nor willCloseWebView:. Transfer
// observers and state to the same feature in the destination window.
- (BOOL)canTransferWebView:(WKWebView *)view;
- (void)transferWebView:(WKWebView *)view toFeature:(id)destination;
// Return YES to take responsibility for the initial or submitted load.
- (BOOL)openInitialPage;
- (BOOL)submitAddress:(NSString *)address;
- (void)willPerformNavigationCommand;
- (BOOL)windowShouldClose;
// One owner across all windows. Handles Quit instead of windowShouldClose.
// If returning NSTerminateLater, call reply once for the entire app.
- (NSApplicationTerminateReply)confirmQuit:(void (^)(BOOL allow))reply;
- (void)windowWillClose;
// After the window has detached and stopped every web view.
- (void)didCloseAllWebViews;
// Pure lookup. Never load a tab or post notifications here. Announce
// independent changes separately with VeinTabsDidChangeNotification.
- (nullable NSURL *)deferredURLForWebView:(WKWebView *)view;
@end

void VeinMoveRecord(NSMapTable *from, NSMapTable *to, id key);

// A popup may share its opener's content controller across windows.
// Look up the receiving feature on each message, including background tabs.
@interface VeinScriptHandler : NSObject <WKScriptMessageHandler, WKScriptMessageHandlerWithReply>
- (instancetype)initWithFeatureClass:(Class)feature;
@end

// Use inside @implementation. Registration order is unspecified.
#define VEIN_FEATURE(ClassName) \
    + (void)load { [VeinBrowser registerFeature:[ClassName class]]; }

uint8_t vein_run(void);

NS_ASSUME_NONNULL_END
