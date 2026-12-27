#import "Permissions.h"
#import "Menus.h"
#import "Profile.h"
#import <AVFoundation/AVFoundation.h>

typedef NS_OPTIONS(uint8_t, Devices) { Camera = 1, Microphone = 2 };
enum { Deny = 0, Grant = 4 };
extern uint8_t vein_permission_decision(uint8_t request, bool foreground, bool systemOK,
                                        uint8_t savedAllow, uint8_t savedDeny);

// Reply bit 0 allows this request. Bit 1 stores the choice.
extern uint8_t vein_permission_reply(uint8_t asked, uint8_t current, bool allow, bool deny,
                                     bool remember, bool persistent);

typedef NSDictionary<NSString *, NSNumber *> *Choices;
static NSString *const ProfileKey = @"permissions.media";
static NSHashTable<VeinPermissions *> *windows;

static NSString *Origin(NSString *scheme, NSString *host, NSInteger port) {
    // Display the exact ASCII key, never a page title or a decoded IDN.
    if (![scheme isEqual:@"https"] || !host.length || port < 0 || port > 65535) return nil;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyz0123456789.-_:[]"];
    host = host.lowercaseString;
    if ([host rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) return nil;
    if ([host containsString:@":"] && ![host hasPrefix:@"["]) {
        host = [NSString stringWithFormat:@"[%@]", host];
    }
    NSString *base = [@"https://" stringByAppendingString:host];
    return port && port != 443 ? [base stringByAppendingFormat:@":%ld", (long)port] : base;
}

static NSString *PageOrigin(NSURL *url) {
    // WKSecurityOrigin uses zero for the default port. Never alias explicit :0.
    if (url.port && !url.port.integerValue) return nil;
    return Origin(url.scheme, url.host, url.port.integerValue);
}

static NSString *DeviceName(Devices devices) {
    if (devices == Camera) return @"camera";
    if (devices == Microphone) return @"microphone";
    return @"camera and microphone";
}

static Devices Mask(Choices choices, BOOL allow) {
    return ([choices[@"camera"] isEqual:@(allow)] ? Camera : 0) |
           ([choices[@"microphone"] isEqual:@(allow)] ? Microphone : 0);
}

static BOOL SystemAllows(AVMediaType type) {
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:type];
    return status == AVAuthorizationStatusAuthorized || status == AVAuthorizationStatusNotDetermined;
}

@interface VeinPermissions ()
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, NSString *> *committed;
@property(nonatomic) NSButton *stopButton;
// Only the selected tab may request or retain access.
@property(nonatomic, weak) WKWebView *owner;
@property(nonatomic) Devices granted;
@property(nonatomic) NSAlert *prompt;
@property(nonatomic, copy) void (^reply)(WKPermissionDecision);
@end

@implementation VeinPermissions
VEIN_FEATURE(VeinPermissions)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _committed = [NSMapTable weakToStrongObjectsMapTable];
        if (!windows) windows = [NSHashTable weakObjectsHashTable];
        [windows addObject:self];
        VeinAddMenuItem(VeinMenu(browser, @"Vein"), @"Site Permissions…", @"", 0,
                        self, @selector(showPermissions:));
        _stopButton = [NSButton buttonWithTitle:@"Stop capture" target:self action:@selector(stop:)];
        _stopButton.hidden = YES;
        [browser.trailingControls addArrangedSubview:_stopButton];
    }
    return self;
}

+ (NSDictionary<NSString *, Choices> *)decisionsWithError:(NSError **)error {
    NSError *failure = nil;
    NSDictionary *records = [VeinProfile objectForKey:ProfileKey error:&failure];
    if (failure) {
        if (error) *error = failure;
        return nil;
    }
    if (!records) return @{};
    if (![records isKindOfClass:NSDictionary.class]) goto invalid;
    for (NSString *origin in records) {
        Choices choices = records[origin];
        if (![origin isKindOfClass:NSString.class] ||
            ![PageOrigin([NSURL URLWithString:origin]) isEqual:origin] ||
            ![choices isKindOfClass:NSDictionary.class]) goto invalid;
        for (NSString *device in choices) {
            if (!([device isEqual:@"camera"] || [device isEqual:@"microphone"]) ||
                CFGetTypeID((__bridge CFTypeRef)choices[device]) != CFBooleanGetTypeID()) goto invalid;
        }
    }
    return records;
invalid:
    if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                            code:NSPropertyListReadCorruptError userInfo:nil];
    return nil;
}

- (NSString *)normalOrigin {
    if (!self.owner.configuration.websiteDataStore.isPersistent) return nil;
    return [self.committed objectForKey:self.owner];
}

+ (NSSet<NSString *> *)activeOrigins {
    NSMutableSet *origins = [NSMutableSet set];
    for (VeinPermissions *feature in windows) {
        NSString *origin = feature.normalOrigin;
        if (origin) [origins addObject:origin];
    }
    return origins.copy;
}

+ (BOOL)resetOrigins:(NSSet<NSString *> *)origins error:(NSError **)error {
    return [self resetOrigins:origins device:nil error:error];
}

+ (BOOL)resetOrigins:(NSSet<NSString *> *)origins device:(NSString *)device error:(NSError **)error {
    for (VeinPermissions *feature in windows.allObjects) {
        NSString *origin = feature.normalOrigin;
        if (origin && (!origins || [origins containsObject:origin])) [feature stop:nil];
    }
    if (!origins) return [VeinProfile setObject:nil forKey:ProfileKey error:error];
    NSMutableDictionary *records = [[self decisionsWithError:error] mutableCopy];
    if (!records) return NO;
    for (NSString *origin in origins) {
        NSMutableDictionary *choices = [records[origin] mutableCopy];
        if (device) [choices removeObjectForKey:device];
        records[origin] = device && choices.count ? choices : nil;
    }
    return [VeinProfile setObject:records.count ? records : nil forKey:ProfileKey error:error];
}

- (BOOL)remember:(BOOL)allow devices:(Devices)devices origin:(NSString *)origin {
    NSMutableDictionary *records = [[VeinPermissions decisionsWithError:NULL] mutableCopy];
    if (!records) return NO;
    NSMutableDictionary *choices = [records[origin] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (devices & Camera) choices[@"camera"] = @(allow);
    if (devices & Microphone) choices[@"microphone"] = @(allow);
    records[origin] = choices;
    return [VeinProfile setObject:records forKey:ProfileKey error:NULL];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return self.browser.webView.configuration.websiteDataStore.isPersistent &&
           !self.browser.window.attachedSheet;
}

- (void)showPermissions:(id)sender {
    if (![self validateMenuItem:sender]) return;
    NSError *error = nil;
    NSDictionary *records = [VeinPermissions decisionsWithError:&error];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Site Permissions";
    [alert addButtonWithTitle:@"Done"];
    NSPopUpButton *list = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 420, 26)];
    [list setAccessibilityLabel:@"Saved site permissions"];
    for (NSString *origin in [records.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        Choices choices = records[origin];
        for (NSString *device in [choices.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSString *action = choices[device].boolValue ? @"Allow" : @"Deny";
            [list addItemWithTitle:[NSString stringWithFormat:@"%@ %@ — %@", action, device, origin]];
            list.lastItem.representedObject = @[origin, device];
        }
    }
    if (list.numberOfItems) {
        alert.informativeText = @"Forgetting a choice stops capture for that site. Vein will ask again.";
        alert.accessoryView = list;
        [alert addButtonWithTitle:@"Forget Selected"];
    } else {
        alert.informativeText = error.localizedDescription ?: @"No saved camera or microphone choices.";
    }
    dispatch_block_t restore = VeinCaptureFocus(self.browser);
    [alert beginSheetModalForWindow:self.browser.window completionHandler:^(NSModalResponse result) {
        restore();
        if (result != NSAlertSecondButtonReturn) return;
        NSArray *pair = list.selectedItem.representedObject;
        NSError *failure = nil;
        if (![VeinPermissions resetOrigins:[NSSet setWithObject:pair[0]] device:pair[1] error:&failure]) {
            [self.browser.window presentError:failure];
        }
    }];
}

- (BOOL)systemAllowsDevices:(Devices)devices {
    return (!(devices & Camera) || SystemAllows(AVMediaTypeVideo)) &&
           (!(devices & Microphone) || SystemAllows(AVMediaTypeAudio));
}

- (BOOL)current:(WKWebView *)view origin:(NSString *)origin {
    return view == self.browser.webView && self.browser.window.isVisible &&
           !self.browser.window.isMiniaturized &&
           [[self.committed objectForKey:view] isEqual:origin] && [PageOrigin(view.URL) isEqual:origin];
}

- (uint8_t)decisionFor:(WKWebView *)view origin:(NSString *)origin devices:(Devices)devices {
    BOOL current = [self current:view origin:origin];
    NSDictionary *records = @{};
    if (current && view.configuration.websiteDataStore.isPersistent) {
        records = [VeinPermissions decisionsWithError:NULL];
        if (!records) return Deny;
    }
    Choices saved = records[origin];
    return vein_permission_decision(devices, current, [self systemAllowsDevices:devices],
                                    Mask(saved, YES), Mask(saved, NO));
}

- (void)webView:(WKWebView *)view requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
    initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type
    decisionHandler:(void (^)(WKPermissionDecision))reply {
    Devices devices = 0;
    switch (type) {
        case WKMediaCaptureTypeCamera: devices = Camera; break;
        case WKMediaCaptureTypeMicrophone: devices = Microphone; break;
        case WKMediaCaptureTypeCameraAndMicrophone: devices = Camera | Microphone; break;
        default: break;
    }
    NSString *key = Origin(origin.protocol, origin.host, origin.port);
    WKSecurityOrigin *source = frame.securityOrigin;
    if (!key || !frame.isMainFrame || frame.webView != view ||
        ![key isEqual:Origin(source.protocol, source.host, source.port)] ||
        self.prompt || self.browser.window.attachedSheet || !self.browser.window.isKeyWindow) {
        reply(WKPermissionDecisionDeny);
        return;
    }
    uint8_t decision = [self decisionFor:view origin:key devices:devices];
    if (decision == Deny) {
        reply(WKPermissionDecisionDeny);
        return;
    }
    self.owner = view;
    if (decision == Grant) {
        self.granted |= devices;
        reply(WKPermissionDecisionGrant);
        return;
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"Allow access to your %@?", DeviceName(decision)];
    NSString *detail = decision == devices ? @"This choice applies to this request." :
        [NSString stringWithFormat:@"You already allowed the %@. This request needs both devices.",
                                   DeviceName(devices ^ decision)];
    alert.informativeText = [NSString stringWithFormat:@"%@\n\n%@", key, detail];
    [alert addButtonWithTitle:@"Don’t Allow"].keyEquivalent = @"\e";
    [alert addButtonWithTitle:@"Allow"].keyEquivalent = @"";
    if (view.configuration.websiteDataStore.isPersistent) {
        alert.showsSuppressionButton = YES;
        alert.suppressionButton.title = @"Remember for this site";
    }
    self.prompt = alert;
    self.reply = reply;
    __weak NSAlert *pending = alert;
    [alert beginSheetModalForWindow:self.browser.window completionHandler:^(NSModalResponse result) {
        NSAlert *sheet = pending;
        if (!sheet || sheet != self.prompt) return;
        BOOL remember = sheet.showsSuppressionButton && sheet.suppressionButton.state == NSControlStateValueOn;
        void (^finish)(WKPermissionDecision) = self.reply;
        self.prompt = nil;
        self.reply = nil;
        // Check the tab, OS status and any choices made in other windows again.
        uint8_t current = [self decisionFor:view origin:key devices:devices];
        uint8_t choice = vein_permission_reply(decision, current, result == NSAlertSecondButtonReturn,
            result == NSAlertFirstButtonReturn, remember, view.configuration.websiteDataStore.isPersistent);
        BOOL allow = choice & 1;
        if ((choice & 2) && ![self remember:allow devices:decision origin:key]) allow = NO;
        if (allow) self.granted |= devices;
        if (!self.granted) self.owner = nil;
        finish(allow ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
    }];
}

- (void)stop:(id)sender {
    WKWebView *view = self.owner;
    Devices granted = self.granted;
    self.owner = nil;
    self.granted = 0;
    NSAlert *prompt = self.prompt;
    void (^finish)(WKPermissionDecision) = self.reply;
    self.prompt = nil;
    self.reply = nil;
    if (prompt) {
        [prompt.window.sheetParent endSheet:prompt.window returnCode:NSModalResponseCancel];
        finish(WKPermissionDecisionDeny);
    }
    if (granted & Camera) [view setCameraCaptureState:WKMediaCaptureStateNone completionHandler:nil];
    if (granted & Microphone) [view setMicrophoneCaptureState:WKMediaCaptureStateNone completionHandler:nil];
}

static char CaptureObserver;
- (void)configureWebView:(WKWebView *)view {
    [view addObserver:self forKeyPath:@"cameraCaptureState" options:0 context:&CaptureObserver];
    [view addObserver:self forKeyPath:@"microphoneCaptureState" options:0 context:&CaptureObserver];
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object
                       change:(NSDictionary *)change context:(void *)context {
    if (context != &CaptureObserver) {
        [super observeValueForKeyPath:path ofObject:object change:change context:context];
        return;
    }
    WKWebView *view = object;
    Devices active = (view.cameraCaptureState != WKMediaCaptureStateNone ? Camera : 0) |
                     (view.microphoneCaptureState != WKMediaCaptureStateNone ? Microphone : 0);
    // A delayed start after Stop, a switch or revocation must not restore capture.
    Devices allowed = view == self.owner ? self.granted : 0;
    if (view == self.browser.webView) {
        self.stopButton.hidden = !active;
        if (active) self.stopButton.title = [@"Stop " stringByAppendingString:DeviceName(active)];
    }
    if (active & ~allowed & Camera) [view setCameraCaptureState:WKMediaCaptureStateNone completionHandler:nil];
    if (active & ~allowed & Microphone) [view setMicrophoneCaptureState:WKMediaCaptureStateNone completionHandler:nil];
}

- (void)willHideWebView:(WKWebView *)view {
    if (self.owner == view) [self stop:nil];
    self.stopButton.hidden = YES;
}

- (void)invalidateDocument:(WKWebView *)view {
    [self.committed removeObjectForKey:view];
    if (self.owner == view) [self stop:nil];
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    [self invalidateDocument:view];
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    [self invalidateDocument:view];
    NSString *origin = PageOrigin(view.URL);
    if (origin) [self.committed setObject:origin forKey:view];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [self invalidateDocument:view];
}

- (void)willCloseWebView:(WKWebView *)view {
    [self invalidateDocument:view];
    [view removeObserver:self forKeyPath:@"cameraCaptureState" context:&CaptureObserver];
    [view removeObserver:self forKeyPath:@"microphoneCaptureState" context:&CaptureObserver];
}

- (void)windowWillClose {
    [self stop:nil];
    [windows removeObject:self];
}
@end
