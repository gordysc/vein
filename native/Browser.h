#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

@protocol VeinFeature;

@interface VeinBrowser : NSWindowController
@property(nonatomic, readonly) NSArray<id<VeinFeature>> *features;
@property(nonatomic, readonly) WKWebView *webView;
@property(nonatomic, readonly) NSTextField *addressField;
@property(nonatomic, readonly) NSStackView *leadingControls;
@property(nonatomic, readonly) NSStackView *trailingControls;
@property(nonatomic, readonly) NSStackView *topRows;
@property(nonatomic, readonly) NSStackView *bottomRows;

- (void)focusAddress;
- (nullable id)featureOfClass:(Class)featureClass;
- (WKWebView *)newWebView;
- (WKWebView *)newWebViewWithConfiguration:(WKWebViewConfiguration *)configuration;
- (void)showWebView:(WKWebView *)view;
- (void)closeWebView:(WKWebView *)view;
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
// Return YES to take responsibility for the initial or submitted load.
- (BOOL)openInitialPage;
- (BOOL)submitAddress:(NSString *)address;
- (BOOL)windowShouldClose;
- (void)windowWillClose;
@end

// Use inside @implementation. Registration order is unspecified.
void VeinRegisterFeature(Class<VeinFeature> feature);
#define VEIN_FEATURE(ClassName) \
    + (void)load { VeinRegisterFeature([ClassName class]); }

uint8_t vein_run(void);

NS_ASSUME_NONNULL_END
