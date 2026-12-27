#import "TestApp.h"
#import "Contexts.h"
#import "Permissions.h"
#import "Profile.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <sys/stat.h>

#define CHECK(ok) do { if (!(ok)) { fprintf(stderr, "Permission check failed at %d\n", __LINE__); exit(1); } } while (0)

// No page loads, device requests or TCC prompts. Drive the real UI delegate,
// AppKit sheet and profile with simulated frame, origin and capture state.
@interface PermissionView : NSView
@property(nonatomic) NSURL *URL;
@property(nonatomic) NSURL *committedURL;
@property(nonatomic) WKWebViewConfiguration *configuration;
@property(nonatomic) WKMediaCaptureState cameraCaptureState;
@property(nonatomic) WKMediaCaptureState microphoneCaptureState;
@property(nonatomic) BOOL delayCameraStop;
@end
@implementation PermissionView
- (void)setCameraCaptureState:(WKMediaCaptureState)state completionHandler:(dispatch_block_t)done {
    if (self.delayCameraStop && state == WKMediaCaptureStateNone) return;
    self.cameraCaptureState = state;
    if (done) done();
}
- (void)setMicrophoneCaptureState:(WKMediaCaptureState)state completionHandler:(dispatch_block_t)done {
    self.microphoneCaptureState = state;
    if (done) done();
}
@end

@interface PermissionFrame : NSObject
@property(nonatomic) PermissionView *webView;
@property(nonatomic) BOOL isMainFrame;
@end
@implementation PermissionFrame
- (id)securityOrigin { return self; }
- (NSString *)protocol { return self.webView.URL.scheme; }
- (NSString *)host { return self.webView.URL.host; }
- (NSInteger)port { return self.webView.URL.port.integerValue; }
@end

@interface PermissionWindow : NSWindow
@property(nonatomic) NSError *presentedError;
@property(nonatomic) BOOL simulateMinimized;
@end
@implementation PermissionWindow
- (BOOL)isKeyWindow { return YES; }
- (BOOL)isMiniaturized { return self.simulateMinimized; }
- (BOOL)presentError:(NSError *)error {
    self.presentedError = error;
    return YES;
}
@end

@interface PermissionBrowser : NSObject
@property(nonatomic) PermissionWindow *window;
@property(nonatomic) NSStackView *trailingControls;
@property(nonatomic) NSTextField *addressField;
@property(nonatomic) PermissionView *webView;
@property(nonatomic) NSArray *features;
@end
@implementation PermissionBrowser
- (id)featureOfClass:(Class)type {
    if (type == NSClassFromString(@"VeinTrust")) return self;
    for (id feature in self.features) {
        if ([feature isKindOfClass:type]) return feature;
    }
    return nil;
}
- (NSURL *)committedURLForWebView:(PermissionView *)view { return view.committedURL; }
- (void)focusAddress { [self.window makeFirstResponder:self.addressField]; }
@end

static AVAuthorizationStatus video = AVAuthorizationStatusAuthorized;
static AVAuthorizationStatus audio = AVAuthorizationStatusNotDetermined;
static AVAuthorizationStatus SimulateOS(id self, SEL selector, AVMediaType type) {
    return [type isEqual:AVMediaTypeVideo] ? video : audio;
}
static VeinPermissions *permissions;
static VeinContexts *contexts;
static PermissionBrowser *host;
static NSInteger replies;
static WKPermissionDecision answer;

static NSAlert *Request(PermissionView *view, WKMediaCaptureType type, BOOL mainFrame) {
    PermissionFrame *frame = [PermissionFrame new];
    frame.webView = view;
    frame.isMainFrame = mainFrame;
    replies = 0;
    [contexts webView:(id)view requestMediaCapturePermissionForOrigin:(id)frame
        initiatedByFrame:(id)frame type:type decisionHandler:^(WKPermissionDecision decision) {
            CHECK(++replies == 1);
            answer = decision;
        }];
    return [permissions valueForKey:@"prompt"];
}

static void Expect(WKPermissionDecision decision) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:3];
    while (host.window.attachedSheet || !replies) {
        CHECK(end.timeIntervalSinceNow > 0);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    CHECK(replies == 1 && answer == decision);
}

static void Choose(NSAlert *prompt, NSModalResponse result, BOOL remember) {
    CHECK(prompt && host.window.attachedSheet == prompt.window && !replies);
    if (remember) {
        CHECK(prompt.showsSuppressionButton);
        prompt.suppressionButton.state = NSControlStateValueOn;
    }
    [host.window endSheet:prompt.window returnCode:result];
    Expect(result == NSAlertSecondButtonReturn ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
}

static PermissionView *Tab(NSString *address, BOOL persistent) {
    PermissionView *tab = [PermissionView new];
    tab.URL = [NSURL URLWithString:address];
    tab.committedURL = tab.URL;
    tab.configuration = [WKWebViewConfiguration new];
    if (!persistent) tab.configuration.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [permissions configureWebView:(id)tab];
    [permissions webView:(id)tab didCommitNavigation:nil];
    return tab;
}

static id ControlIn(NSView *view, Class type, NSString *title) {
    if ([view isKindOfClass:type] && (!title || [[(NSButton *)view title] isEqual:title])) return view;
    for (NSView *child in view.subviews) {
        id control = ControlIn(child, type, title);
        if (control) return control;
    }
    return nil;
}

void VeinTest(VeinBrowser *browser) {
    Class api = NSClassFromString(@"VeinPermissions");
    CHECK([browser featureOfClass:api]);
    CHECK([browser.webView.UIDelegate isKindOfClass:NSClassFromString(@"VeinContexts")]);
    Class simulation = objc_allocateClassPair(api, "SimulatedPermissions", 0);
    SEL status = NSSelectorFromString(@"authorizationForMediaType:");
    CHECK(class_addMethod(simulation, status, (IMP)SimulateOS,
                          method_getTypeEncoding(class_getInstanceMethod(api, status))));
    objc_registerClassPair(simulation);
    host = [PermissionBrowser new];
    host.window = [[PermissionWindow alloc] initWithContentRect:NSMakeRect(0, 0, 680, 440)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    host.window.releasedWhenClosed = NO;
    [host.window orderFront:nil];
    host.addressField = [NSTextField textFieldWithString:@""];
    [host.window.contentView addSubview:host.addressField];
    host.trailingControls = [NSStackView new];
    permissions = [[simulation alloc] initWithBrowser:(id)host];
    contexts = [[NSClassFromString(@"VeinContexts") alloc] initWithBrowser:(id)host];
    host.features = @[contexts, permissions];
    NSString *first = @"https://one.test";
    NSString *second = @"https://two.test:8443";
    PermissionView *a = Tab(@"https://one.test:443/path", YES);
    PermissionView *b = Tab(second, YES);
    host.webView = a;
    WKMediaCaptureType camera = WKMediaCaptureTypeCamera;
    WKMediaCaptureType mic = WKMediaCaptureTypeMicrophone;
    PermissionFrame *foreign = [PermissionFrame new];
    foreign.webView = b;
    PermissionFrame *source = [PermissionFrame new];
    source.webView = a;
    source.isMainFrame = YES;
    [contexts webView:(id)a requestMediaCapturePermissionForOrigin:(id)foreign
        initiatedByFrame:(id)source type:camera decisionHandler:^(WKPermissionDecision decision) {
            CHECK(decision == WKPermissionDecisionDeny);
            replies++;
        }];
    CHECK(replies == 1);
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
    if (@available(macOS 27.0, *)) {
        [contexts webView:(id)a requestGeolocationPermissionForOrigin:(id)source
            initiatedByFrame:(id)source decisionHandler:^(WKPermissionDecision decision) {
                CHECK(decision == WKPermissionDecisionDeny);
                replies++;
            }];
        CHECK(replies == 2);
    }
#endif
    Request(b, camera, YES); Expect(WKPermissionDecisionDeny);
    Request(a, camera, NO); Expect(WKPermissionDecisionDeny);
    Request(a, (WKMediaCaptureType)99, YES); Expect(WKPermissionDecisionDeny);
    NSAlert *prompt = Request(a, camera, YES);
    CHECK([prompt.messageText containsString:@"camera"] && [prompt.informativeText containsString:first]);
    Choose(prompt, NSModalResponseCancel, NO);
    prompt = Request(a, mic, YES);
    CHECK(prompt);
    audio = AVAuthorizationStatusRestricted;
    [host.window endSheet:prompt.window returnCode:NSAlertSecondButtonReturn];
    Expect(WKPermissionDecisionDeny);
    audio = AVAuthorizationStatusAuthorized;
    VeinPermissions *other = [browser featureOfClass:api];
    [other showPermissions:nil];
    NSPopUpButton *mirror = ControlIn(browser.window.attachedSheet.contentView, NSPopUpButton.class, nil);
    CHECK(mirror && !mirror.numberOfItems);
    Choose(Request(a, mic, YES), NSAlertFirstButtonReturn, YES);
    CHECK(mirror.numberOfItems == 1 && [mirror.selectedItem.title containsString:@"Deny microphone"]);
    Request(a, mic, YES); Expect(WKPermissionDecisionDeny);
    Choose(Request(a, camera, YES), NSAlertSecondButtonReturn, NO);
    CHECK(![api decisionsWithError:NULL][first][@"camera"]);
    Choose(Request(a, camera, YES), NSAlertSecondButtonReturn, YES);
    CHECK(mirror.numberOfItems == 2 && [mirror.selectedItem.title containsString:@"Deny microphone"]);
    [browser.window endSheet:browser.window.attachedSheet];
    Request(a, camera, YES); Expect(WKPermissionDecisionGrant);
    Request(a, WKMediaCaptureTypeCameraAndMicrophone, YES); Expect(WKPermissionDecisionDeny);
    video = AVAuthorizationStatusDenied;
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    video = AVAuthorizationStatusAuthorized;
    a.cameraCaptureState = WKMediaCaptureStateActive;
    CHECK(![permissions canTransferWebView:(id)a]);
    a.cameraCaptureState = WKMediaCaptureStateNone;
    CHECK([permissions canTransferWebView:(id)a]);
    Request(a, camera, YES); Expect(WKPermissionDecisionGrant);
    CHECK(![permissions canTransferWebView:(id)a]);
    // A grant can be followed by device failure and no KVO change.
    NSButton *stop = host.trailingControls.arrangedSubviews.firstObject;
    CHECK(!stop.hidden && [stop.title containsString:@"camera"]);
    [stop performClick:nil];
    CHECK(stop.hidden && [permissions canTransferWebView:(id)a]);
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    a.cameraCaptureState = WKMediaCaptureStateActive;
    CHECK(stop.hidden && a.cameraCaptureState == WKMediaCaptureStateNone);
    [permissions webView:(id)a didCommitNavigation:nil];
    Request(a, camera, YES); Expect(WKPermissionDecisionGrant);
    a.cameraCaptureState = WKMediaCaptureStateActive;
    CHECK(!stop.hidden && [stop.title containsString:@"camera"]);
    [stop performClick:nil];
    CHECK(stop.hidden && a.cameraCaptureState == WKMediaCaptureStateNone);
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    WKNavigation *old = (id)[NSObject new];
    NSError *cancelled = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
    [permissions webView:(id)a didStartProvisionalNavigation:old];
    [permissions webView:(id)a didFailProvisionalNavigation:old withError:cancelled];
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    a.cameraCaptureState = WKMediaCaptureStateActive;
    CHECK(stop.hidden && a.cameraCaptureState == WKMediaCaptureStateNone);
    // A commits while WebKit already reports the URL of a second request.
    a.URL = b.URL;
    [permissions webView:(id)a didCommitNavigation:nil];
    [permissions webView:(id)a didStartProvisionalNavigation:old];
    a.URL = a.committedURL;
    [permissions webView:(id)a didFailProvisionalNavigation:old withError:cancelled];
    Request(a, camera, YES); Expect(WKPermissionDecisionGrant);
    a.cameraCaptureState = WKMediaCaptureStateActive;
    a.delayCameraStop = YES;
    [permissions willHideWebView:(id)a];
    CHECK(stop.hidden);
    [permissions didShowWebView:(id)a];
    CHECK(!stop.hidden && a.cameraCaptureState == WKMediaCaptureStateActive);
    a.delayCameraStop = NO;
    a.cameraCaptureState = WKMediaCaptureStateNone;
    Request(a, camera, YES); Expect(WKPermissionDecisionGrant);
    a.cameraCaptureState = WKMediaCaptureStateActive;
    [permissions willHideWebView:(id)a];
    CHECK(stop.hidden && a.cameraCaptureState == WKMediaCaptureStateNone);
    host.webView = b;
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    prompt = Request(b, camera, YES);
    CHECK([prompt.informativeText containsString:second]);
    WKNavigation *latest = (id)[NSObject new];
    [permissions webView:(id)b didStartProvisionalNavigation:old];
    Expect(WKPermissionDecisionDeny);
    [permissions webView:(id)b didStartProvisionalNavigation:latest];
    [permissions webView:(id)b didFailProvisionalNavigation:old withError:cancelled];
    Request(b, camera, YES); Expect(WKPermissionDecisionDeny);
    [permissions webView:(id)b didFailProvisionalNavigation:latest withError:cancelled];
    Choose(Request(b, camera, YES), NSAlertSecondButtonReturn, YES);
    prompt = Request(b, WKMediaCaptureTypeCameraAndMicrophone, YES);
    CHECK([prompt.messageText containsString:@"microphone"] && [prompt.informativeText containsString:@"camera"]);
    Choose(prompt, NSAlertSecondButtonReturn, NO);
    b.microphoneCaptureState = WKMediaCaptureStateActive;
    b.cameraCaptureState = WKMediaCaptureStateMuted;
    CHECK(!stop.hidden && [[api activeOrigins] containsObject:second]);
    CHECK([stop.title containsString:@"camera and microphone"]);
    CHECK([api resetOrigins:[NSSet setWithObject:second] error:NULL]);
    CHECK(stop.hidden && b.cameraCaptureState == WKMediaCaptureStateNone);
    CHECK(b.microphoneCaptureState == WKMediaCaptureStateNone);
    CHECK(![api decisionsWithError:NULL][second] && [api decisionsWithError:NULL][first].count == 2);
    CHECK(Request(b, camera, YES));
    [permissions willCloseWebView:(id)b];
    Expect(WKPermissionDecisionDeny);

    PermissionView *private = Tab(first, NO);
    host.webView = private;
    prompt = Request(private, camera, YES);
    CHECK(prompt && !prompt.showsSuppressionButton && ![api activeOrigins].count);
    Choose(prompt, NSAlertFirstButtonReturn, NO);
    Choose(Request(private, mic, YES), NSAlertSecondButtonReturn, NO);
    CHECK([api decisionsWithError:NULL][first][@"camera"].boolValue);
    CHECK(![api decisionsWithError:NULL][first][@"microphone"].boolValue);
    [permissions willCloseWebView:(id)private];
    host.webView = a;
    host.window.simulateMinimized = YES;
    [permissions showPermissions:nil];
    CHECK(!host.window.attachedSheet);
    host.window.simulateMinimized = NO;
    [permissions showPermissions:nil];
    NSWindow *sheet = host.window.attachedSheet;
    NSPopUpButton *list = ControlIn(sheet.contentView, NSPopUpButton.class, nil);
    CHECK(list.numberOfItems == 2 && [list.selectedItem.title containsString:first]);
    CHECK([list.selectedItem.title containsString:@"Allow camera"]);
    [other showPermissions:nil];
    mirror = ControlIn(browser.window.attachedSheet.contentView, NSPopUpButton.class, nil);
    CHECK(mirror.numberOfItems == 2);
    [host.window endSheet:sheet returnCode:NSAlertSecondButtonReturn];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:3];
    while (host.window.attachedSheet || [api decisionsWithError:NULL][first].count == 2) {
        CHECK(end.timeIntervalSinceNow > 0);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    CHECK([api decisionsWithError:NULL][first][@"microphone"]);
    CHECK(mirror.numberOfItems == 1 && [mirror.lastItem.title containsString:@"microphone"]);
    NSButton *forgetSelected = ControlIn(browser.window.attachedSheet.contentView, NSButton.class, @"Forget Selected");
    CHECK(!mirror.selectedItem && forgetSelected && !forgetSelected.enabled);
    CHECK([api resetOrigins:[NSSet setWithObject:second] error:NULL]);
    CHECK(!mirror.selectedItem && !forgetSelected.enabled);
    [mirror selectItemAtIndex:0];
    CHECK([mirror sendAction:mirror.action to:mirror.target] && forgetSelected.enabled);
    CHECK(Request(a, camera, YES));
    CHECK([api resetOrigins:nil error:NULL] && ![api decisionsWithError:NULL].count);
    CHECK(!mirror.numberOfItems);
    [browser.window endSheet:browser.window.attachedSheet];
    Expect(WKPermissionDecisionDeny);
    CHECK(Request(a, camera, YES));
    [permissions willHideWebView:(id)a];
    Expect(WKPermissionDecisionDeny);
    Class profile = NSClassFromString(@"VeinProfile");
    CHECK([profile setObject:@"invalid" forKey:@"permissions.media" error:NULL]);
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    [permissions showPermissions:nil];
    NSButton *forget = ControlIn(host.window.attachedSheet.contentView, NSButton.class, @"Forget All");
    CHECK(forget);
    [forget performClick:nil];
    end = [NSDate dateWithTimeIntervalSinceNow:3];
    while (host.window.attachedSheet || ![api decisionsWithError:NULL]) {
        CHECK(end.timeIntervalSinceNow > 0);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    // Force an atomic write failure while keeping the disposable profile readable.
    NSString *home = NSProcessInfo.processInfo.environment[@"CFFIXED_USER_HOME"];
    NSString *directory = [home stringByAppendingPathComponent:@"Library/Application Support/Vein"];
    prompt = Request(a, camera, YES);
    CHECK(prompt.showsSuppressionButton);
    prompt.suppressionButton.state = NSControlStateValueOn;
    CHECK(chmod(directory.fileSystemRepresentation, 0500) == 0);
    [host.window endSheet:prompt.window returnCode:NSAlertSecondButtonReturn];
    Expect(WKPermissionDecisionDeny);
    CHECK(chmod(directory.fileSystemRepresentation, 0700) == 0);
    CHECK(host.window.presentedError && ![api decisionsWithError:NULL].count);

    // Regression: stat-validated cache hit and invalidation on external mutation,
    // corruption, unreadable mode, deletion, and resetOrigins:.
    NSString *plistPath = [directory stringByAppendingPathComponent:@"profile.plist"];
    CHECK([profile setObject:@{first: @{@"camera": @YES}} forKey:@"permissions.media" error:NULL]);
    NSError *cacheError = nil;
    NSDictionary *cached1 = [api decisionsWithError:&cacheError];
    NSDictionary *cached2 = [api decisionsWithError:&cacheError];
    CHECK(cached1 && !cacheError && cached1 == cached2 && [cached1[first][@"camera"] boolValue]);
    NSData *plistBackup = [NSData dataWithContentsOfFile:plistPath];
    CHECK(plistBackup.length > 0);
    NSMutableDictionary *rawPlist = [[NSPropertyListSerialization propertyListWithData:plistBackup
        options:NSPropertyListMutableContainersAndLeaves format:NULL error:nil] mutableCopy];
    CHECK(rawPlist);
    rawPlist[@"records"][@"permissions.media"] = @{first: @{@"camera": @NO}};
    NSData *mutatedPlist = [NSPropertyListSerialization dataWithPropertyList:rawPlist
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    CHECK([mutatedPlist writeToFile:plistPath atomically:NO]);
    NSDictionary *reloaded = [api decisionsWithError:&cacheError];
    CHECK(reloaded && !cacheError && reloaded != cached1 && ![reloaded[first][@"camera"] boolValue]);
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    CHECK([[@"corrupt" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:plistPath atomically:NO]);
    cacheError = nil;
    CHECK(![api decisionsWithError:&cacheError] && cacheError);
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    CHECK([plistBackup writeToFile:plistPath atomically:YES]);
    cacheError = nil;
    cached1 = [api decisionsWithError:&cacheError];
    CHECK(cached1 && !cacheError && [cached1[first][@"camera"] boolValue]);
    CHECK(chmod(plistPath.fileSystemRepresentation, 0000) == 0);
    cacheError = nil;
    CHECK(![api decisionsWithError:&cacheError] && cacheError);
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    CHECK(chmod(plistPath.fileSystemRepresentation, 0600) == 0);
    cacheError = nil;
    cached1 = [api decisionsWithError:&cacheError];
    CHECK(cached1 && !cacheError && [cached1[first][@"camera"] boolValue]);
    CHECK(unlink(plistPath.fileSystemRepresentation) == 0);
    cacheError = nil;
    CHECK(![api decisionsWithError:&cacheError] && cacheError);
    Request(a, camera, YES); Expect(WKPermissionDecisionDeny);
    CHECK([plistBackup writeToFile:plistPath atomically:YES]);
    cacheError = nil;
    CHECK([api decisionsWithError:&cacheError][first][@"camera"].boolValue);
    CHECK([api resetOrigins:[NSSet setWithObject:first] error:&cacheError]);
    NSDictionary *afterReset1 = [api decisionsWithError:&cacheError];
    NSDictionary *afterReset2 = [api decisionsWithError:&cacheError];
    CHECK(afterReset1 && !cacheError && afterReset1 == afterReset2 && !afterReset1.count);

    // Regression: large refreshManager: correctness (count, order, representedObjects, selection).
    NSMutableDictionary *bulk = [NSMutableDictionary dictionaryWithCapacity:1000];
    for (NSInteger i = 0; i < 1000; i++) {
        NSString *origin = [NSString stringWithFormat:@"https://bulk-%04ld.test", (long)i];
        bulk[origin] = @{@"camera": (i % 2 == 0) ? @YES : @NO, @"microphone": (i % 2 == 1) ? @YES : @NO};
    }
    CHECK([profile setObject:bulk forKey:@"permissions.media" error:NULL]);
    [permissions showPermissions:nil];
    NSWindow *bulkSheet = host.window.attachedSheet;
    NSPopUpButton *bulkList = ControlIn(bulkSheet.contentView, NSPopUpButton.class, nil);
    NSButton *bulkForget = ControlIn(bulkSheet.contentView, NSButton.class, @"Forget Selected");
    CHECK(bulkList && bulkForget && bulkList.numberOfItems == 2000 && bulkList.enabled && bulkForget.enabled);
    for (NSInteger i = 0; i < 1000; i++) {
        NSString *origin = [NSString stringWithFormat:@"https://bulk-%04ld.test", (long)i];
        NSMenuItem *cam = [bulkList itemAtIndex:i * 2];
        NSMenuItem *micItem = [bulkList itemAtIndex:i * 2 + 1];
        NSString *camTitle = [NSString stringWithFormat:@"%@ camera — %@", (i % 2 == 0) ? @"Allow" : @"Deny", origin];
        NSString *micTitle = [NSString stringWithFormat:@"%@ microphone — %@", (i % 2 == 1) ? @"Allow" : @"Deny", origin];
        NSArray *camPair = @[origin, @"camera"];
        NSArray *micPair = @[origin, @"microphone"];
        CHECK([cam.title isEqual:camTitle] && [cam.representedObject isEqual:camPair]);
        CHECK([micItem.title isEqual:micTitle] && [micItem.representedObject isEqual:micPair]);
    }
    NSArray *firstPair = @[@"https://bulk-0000.test", @"camera"];
    NSArray *midPair = @[@"https://bulk-0500.test", @"camera"];
    CHECK([bulkList.selectedItem.representedObject isEqual:firstPair]);
    [bulkList selectItemAtIndex:1000];
    CHECK([bulkList sendAction:bulkList.action to:bulkList.target] && bulkForget.enabled);
    CHECK([api resetOrigins:[NSSet setWithObject:@"https://bulk-0999.test"] error:NULL]);
    CHECK(bulkList.numberOfItems == 1998 && bulkForget.enabled);
    CHECK([bulkList.selectedItem.representedObject isEqual:midPair]);
    CHECK([api resetOrigins:[NSSet setWithObject:@"https://bulk-0500.test"] error:NULL]);
    CHECK(bulkList.numberOfItems == 1996 && !bulkList.selectedItem && !bulkForget.enabled);
    [host.window endSheet:bulkSheet returnCode:NSModalResponseCancel];
    end = [NSDate dateWithTimeIntervalSinceNow:3];
    while (host.window.attachedSheet) {
        CHECK(end.timeIntervalSinceNow > 0);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    CHECK([api resetOrigins:nil error:NULL] && ![api decisionsWithError:NULL].count);

    CHECK(Request(a, mic, YES));
    [permissions webViewWebContentProcessDidTerminate:(id)a];
    Expect(WKPermissionDecisionDeny);
    [permissions webView:(id)a didCommitNavigation:nil];
    CHECK(Request(a, mic, YES));
    [permissions windowWillClose];
    Expect(WKPermissionDecisionDeny);
    [permissions willCloseWebView:(id)a];
    [host.window close];
    VeinTestPass(browser);
}
