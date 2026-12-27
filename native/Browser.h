#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface VeinBrowser : NSWindowController
@property(nonatomic, readonly) WKWebView *webView;
@property(nonatomic, readonly) NSTextField *addressField;
@property(nonatomic, readonly) NSStackView *leadingControls;
@property(nonatomic, readonly) NSStackView *trailingControls;
@property(nonatomic, readonly) NSStackView *topRows;
@property(nonatomic, readonly) NSStackView *bottomRows;

- (void)focusAddress;
- (nullable id)featureOfClass:(Class)featureClass;
- (WKWebView *)newWebView;
- (void)showWebView:(WKWebView *)view;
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
- (void)didShowWebView:(WKWebView *)view;
- (BOOL)submitAddress:(NSString *)address;
- (void)windowWillClose;
@end

// Use inside @implementation. Registration order is unspecified.
void VeinRegisterFeature(Class<VeinFeature> feature);
#define VEIN_FEATURE(ClassName) \
    + (void)load { VeinRegisterFeature([ClassName class]); }

uint8_t vein_run(void);

NS_ASSUME_NONNULL_END
