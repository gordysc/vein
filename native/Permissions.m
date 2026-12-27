#import "Permissions.h"
#import "Menus.h"
#import "Profile.h"
#import <AVFoundation/AVFoundation.h>
#import <string.h>
#import <sys/stat.h>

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
static NSDictionary<NSString *, Choices> *cachedDecisions;
static id cachedRawRecords;
static struct stat cachedStat;
static BOOL hasCachedStat;

static BOOL StatProfile(struct stat *st) {
    static char *path;
    if (!path) {
        NSURL *support = [NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory
            inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:nil];
        NSURL *file = [[support URLByAppendingPathComponent:@"Vein" isDirectory:YES]
            URLByAppendingPathComponent:@"profile.plist"];
        if (file) path = strdup(file.fileSystemRepresentation);
    }
    return path && stat(path, st) == 0;
}

static BOOL SameStat(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev &&
           a->st_ino == b->st_ino &&
           a->st_size == b->st_size &&
           a->st_mode == b->st_mode &&
           a->st_mtimespec.tv_sec == b->st_mtimespec.tv_sec &&
           a->st_mtimespec.tv_nsec == b->st_mtimespec.tv_nsec &&
           a->st_ctimespec.tv_sec == b->st_ctimespec.tv_sec &&
           a->st_ctimespec.tv_nsec == b->st_ctimespec.tv_nsec;
}

static void InvalidateCache(void) {
    cachedDecisions = nil;
    cachedRawRecords = nil;
    hasCachedStat = NO;
}

static NSDictionary<NSString *, Choices> *ImmutableDecisions(NSDictionary *records) {
    if (!records.count) return @{};
    NSMutableDictionary *copy = [NSMutableDictionary dictionaryWithCapacity:records.count];
    for (NSString *origin in records) {
        copy[origin] = [records[origin] copy];
    }
    return [copy copy];
}

static NSString *Origin(NSString *scheme, NSString *host, NSInteger port) {
    // Display the exact ASCII key, never a page title or a decoded IDN.
    if (![scheme isEqual:@"https"] || !host.length || port < 0 || port > 65535) return nil;
    static NSCharacterSet *disallowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        disallowed = [NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyz0123456789.-_:[]"].invertedSet;
    });
    host = host.lowercaseString;
    if ([host rangeOfCharacterFromSet:disallowed].location != NSNotFound) return nil;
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

static BOOL SystemAllows(AVAuthorizationStatus status) {
    return status == AVAuthorizationStatusAuthorized || status == AVAuthorizationStatusNotDetermined;
}

@interface VeinPermissionDocument : NSObject
@property(nonatomic, copy) NSString *origin;
@property(nonatomic) id provisional;
@property(nonatomic) Devices stopped;
@end
@implementation VeinPermissionDocument
@end

@interface VeinPermissions ()
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, VeinPermissionDocument *> *documents;
@property(nonatomic) NSButton *stopButton;
@property(nonatomic) NSAlert *manager;
// Only the selected tab may request or retain access.
@property(nonatomic, weak) WKWebView *owner;
@property(nonatomic) Devices granted;
@property(nonatomic) Devices starting;
@property(nonatomic) NSAlert *prompt;
@property(nonatomic, copy) void (^reply)(WKPermissionDecision);
@end

@implementation VeinPermissions
VEIN_FEATURE(VeinPermissions)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _documents = [NSMapTable weakToStrongObjectsMapTable];
        if (!windows) windows = [NSHashTable weakObjectsHashTable];
        [windows addObject:self];
        VeinAddMenuItem(VeinMenu(browser, @"Vein"), @"Site Permissions…", @"", 0,
                        self, @selector(showPermissions:));
        _stopButton = [NSButton buttonWithTitle:@"Stop capture" target:self action:@selector(stopCapture:)];
        _stopButton.hidden = YES;
        [browser.trailingControls addArrangedSubview:_stopButton];
    }
    return self;
}

+ (NSDictionary<NSString *, Choices> *)decisionsWithError:(NSError **)error {
    struct stat st;
    if (hasCachedStat && StatProfile(&st) && SameStat(&st, &cachedStat)) {
        return cachedDecisions;
    }
    NSError *failure = nil;
    NSDictionary *records = [VeinProfile objectForKey:ProfileKey error:&failure];
    if (failure) {
        InvalidateCache();
        if (error) *error = failure;
        return nil;
    }
    if (!records) {
        NSDictionary *empty = @{};
        if (StatProfile(&st)) {
            cachedDecisions = empty;
            cachedRawRecords = nil;
            cachedStat = st;
            hasCachedStat = YES;
        } else {
            InvalidateCache();
        }
        return empty;
    }
    if (cachedDecisions && records == cachedRawRecords) {
        if (StatProfile(&st)) {
            cachedStat = st;
            hasCachedStat = YES;
        } else {
            InvalidateCache();
        }
        return cachedDecisions;
    }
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
    if (StatProfile(&st)) {
        cachedDecisions = records;
        cachedRawRecords = records;
        cachedStat = st;
        hasCachedStat = YES;
    } else {
        InvalidateCache();
    }
    return records;
invalid:
    InvalidateCache();
    if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                            code:NSPropertyListReadCorruptError userInfo:nil];
    return nil;
}

- (NSString *)normalOrigin {
    if (!self.owner.configuration.websiteDataStore.isPersistent) return nil;
    return [self.documents objectForKey:self.owner].origin;
}

+ (NSSet<NSString *> *)activeOrigins {
    NSMutableSet *origins = [NSMutableSet set];
    for (VeinPermissions *feature in windows) {
        NSString *origin = feature.normalOrigin;
        if (origin) [origins addObject:origin];
    }
    return origins.copy;
}

+ (BOOL)saveDecisions:(NSDictionary *)records error:(NSError **)error {
    if (![VeinProfile setObject:records.count ? records : nil forKey:ProfileKey error:error]) {
        InvalidateCache();
        return NO;
    }
    NSDictionary<NSString *, Choices> *snapshot = ImmutableDecisions(records);
    struct stat st;
    if (StatProfile(&st)) {
        cachedDecisions = snapshot;
        cachedRawRecords = nil;
        cachedStat = st;
        hasCachedStat = YES;
    } else {
        InvalidateCache();
    }
    for (VeinPermissions *feature in windows.allObjects) {
        if (feature.manager) [feature refreshManager:snapshot];
    }
    return YES;
}

+ (BOOL)resetOrigins:(NSSet<NSString *> *)origins error:(NSError **)error {
    return [self resetOrigins:origins device:nil error:error];
}

+ (BOOL)resetOrigins:(NSSet<NSString *> *)origins device:(NSString *)device error:(NSError **)error {
    for (VeinPermissions *feature in windows.allObjects) {
        NSString *origin = feature.normalOrigin;
        if (origin && (!origins || [origins containsObject:origin])) [feature endAccess];
    }
    if (!origins) return [self saveDecisions:@{} error:error];
    NSMutableDictionary *records = [[self decisionsWithError:error] mutableCopy];
    if (!records) return NO;
    for (NSString *origin in origins) {
        NSMutableDictionary *choices = [records[origin] mutableCopy];
        if (device) [choices removeObjectForKey:device];
        records[origin] = device && choices.count ? choices : nil;
    }
    return [self saveDecisions:records error:error];
}

- (BOOL)remember:(BOOL)allow devices:(Devices)devices origin:(NSString *)origin error:(NSError **)error {
    NSMutableDictionary *records = [[VeinPermissions decisionsWithError:error] mutableCopy];
    if (!records) return NO;
    NSMutableDictionary *choices = [records[origin] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (devices & Camera) choices[@"camera"] = @(allow);
    if (devices & Microphone) choices[@"microphone"] = @(allow);
    records[origin] = choices;
    return [VeinPermissions saveDecisions:records error:error];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return self.browser.webView.configuration.websiteDataStore.isPersistent &&
           !self.browser.window.isMiniaturized && !self.browser.window.attachedSheet;
}

- (void)refreshManager:(NSDictionary *)records {
    NSAlert *alert = self.manager;
    NSPopUpButton *list = (id)alert.accessoryView;
    if (!list) {
        // Another window fixed the corrupt record. Retire Forget All.
        [self.browser.window endSheet:alert.window returnCode:NSModalResponseCancel];
        return;
    }
    NSArray *selection = list.selectedItem.representedObject;
    BOOL awaitingSelection = list.numberOfItems && !selection;
    [list removeAllItems];
    NSMenu *menu = list.menu;
    if (!menu) {
        menu = [[NSMenu alloc] initWithTitle:@""];
        list.menu = menu;
    }
    NSInteger selectedIndex = -1;
    NSInteger index = 0;
    for (NSString *origin in [records.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        Choices choices = records[origin];
        for (NSString *device in @[@"camera", @"microphone"]) {
            NSNumber *allowed = choices[device];
            if (!allowed) continue;
            NSString *action = allowed.boolValue ? @"Allow" : @"Deny";
            NSString *title = [NSString stringWithFormat:@"%@ %@ — %@", action, device, origin];
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
            NSArray *pair = @[origin, device];
            item.representedObject = pair;
            [menu addItem:item];
            if (selection && [pair isEqual:selection]) selectedIndex = index;
            index++;
        }
    }
    // A removed selection must not redirect a pending Forget to a different site.
    if (awaitingSelection) [list selectItem:nil];
    else if (selection) [list selectItemAtIndex:selectedIndex];
    else if (index > 0) [list selectItemAtIndex:0];
    list.enabled = list.numberOfItems > 0;
    alert.informativeText = list.enabled
        ? @"Forgetting a choice stops capture for that site. If you pressed Stop, the current page stays blocked until you reload or navigate."
        : @"No saved camera or microphone choices.";
    [self selectionChanged:list];
}

- (void)selectionChanged:(NSPopUpButton *)list {
    self.manager.buttons.lastObject.enabled = list.selectedItem != nil;
}

- (void)showPermissions:(id)sender {
    if (![self validateMenuItem:sender]) return;
    NSError *error = nil;
    NSDictionary *records = [VeinPermissions decisionsWithError:&error];
    NSAlert *alert = self.manager = [NSAlert new];
    alert.messageText = @"Site Permissions";
    [alert addButtonWithTitle:@"Done"];
    if (error) {
        alert.informativeText = @"Vein could not read site permissions. Forget all camera and microphone choices to reset them.";
        [alert addButtonWithTitle:@"Forget All"];
    } else {
        NSPopUpButton *list = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 420, 26)];
        [list setAccessibilityLabel:@"Saved site permissions"];
        list.target = self;
        list.action = @selector(selectionChanged:);
        alert.accessoryView = list;
        [alert addButtonWithTitle:@"Forget Selected"];
        [self refreshManager:records];
    }
    dispatch_block_t restore = VeinCaptureFocus(self.browser);
    [alert beginSheetModalForWindow:self.browser.window completionHandler:^(NSModalResponse result) {
        NSPopUpButton *list = (id)self.manager.accessoryView;
        self.manager = nil;
        restore();
        NSArray *pair = list.selectedItem.representedObject;
        if (result != NSAlertSecondButtonReturn || (!error && !pair)) return;
        NSError *failure = nil;
        BOOL saved = error ? [VeinPermissions resetOrigins:nil error:&failure] :
            [VeinPermissions resetOrigins:[NSSet setWithObject:pair[0]] device:pair[1] error:&failure];
        if (!saved) [self.browser.window presentError:failure];
    }];
}

- (AVAuthorizationStatus)authorizationForMediaType:(AVMediaType)type {
    return [AVCaptureDevice authorizationStatusForMediaType:type];
}

- (uint8_t)decisionFor:(WKWebView *)view origin:(NSString *)origin devices:(Devices)devices {
    VeinPermissionDocument *document = [self.documents objectForKey:view];
    BOOL current = view == self.browser.webView && self.browser.window.isVisible &&
        !self.browser.window.isMiniaturized && !document.provisional &&
        [document.origin isEqual:origin] && [PageOrigin(view.URL) isEqual:origin];
    NSDictionary *records = @{};
    if (current && view.configuration.websiteDataStore.isPersistent) {
        records = [VeinPermissions decisionsWithError:NULL];
        if (!records) return Deny;
    }
    Choices saved = records[origin];
    BOOL systemOK = (!(devices & Camera) || SystemAllows([self authorizationForMediaType:AVMediaTypeVideo])) &&
                    (!(devices & Microphone) || SystemAllows([self authorizationForMediaType:AVMediaTypeAudio]));
    return vein_permission_decision(devices, current, systemOK, Mask(saved, YES),
                                    Mask(saved, NO) | document.stopped);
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
        [self grant:devices];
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
        NSError *error = nil;
        if ((choice & 2) && ![self remember:allow devices:decision origin:key error:&error]) allow = NO;
        if (allow) [self grant:devices];
        if (!self.granted) self.owner = nil;
        finish(allow ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
        if (error) [self.browser.window presentError:error];
    }];
}

- (void)grant:(Devices)devices {
    self.granted |= devices;
    self.starting |= devices & ~ActiveDevices(self.owner);
    // Device startup can fail without a KVO change. Let the user revoke
    // the pending grant without guessing when a late start is safe.
    [self refreshCapture:self.owner];
}

- (void)stopCapture:(id)sender {
    WKWebView *view = self.browser.webView;
    VeinPermissionDocument *document = [self.documents objectForKey:view];
    document.stopped |= self.granted | ActiveDevices(view);
    if (self.owner) [self endAccess];
    else [self refreshCapture:view];
}

- (void)endAccess {
    WKWebView *view = self.owner;
    Devices granted = self.granted;
    self.owner = nil;
    self.granted = self.starting = 0;
    if (view == self.browser.webView && !ActiveDevices(view)) self.stopButton.hidden = YES;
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

static Devices ActiveDevices(WKWebView *view) {
    return (view.cameraCaptureState != WKMediaCaptureStateNone ? Camera : 0) |
           (view.microphoneCaptureState != WKMediaCaptureStateNone ? Microphone : 0);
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
    [self refreshCapture:object];
}

- (void)didShowWebView:(WKWebView *)view {
    [self refreshCapture:view];
}

- (void)refreshCapture:(WKWebView *)view {
    Devices active = ActiveDevices(view);
    if (view == self.owner) self.starting &= ~active;
    // A delayed start after Stop, a switch or revocation must not restore capture.
    Devices allowed = view == self.owner ? self.granted : 0;
    if (view == self.browser.webView) {
        Devices stoppable = active | (view == self.owner ? self.starting : 0);
        self.stopButton.hidden = !stoppable;
        if (stoppable) self.stopButton.title = [@"Stop " stringByAppendingString:DeviceName(stoppable)];
    }
    if (active & ~allowed & Camera) [view setCameraCaptureState:WKMediaCaptureStateNone completionHandler:nil];
    if (active & ~allowed & Microphone) [view setMicrophoneCaptureState:WKMediaCaptureStateNone completionHandler:nil];
}

- (void)willHideWebView:(WKWebView *)view {
    if (self.owner == view) [self endAccess];
    self.stopButton.hidden = YES;
}

- (void)invalidateDocument:(WKWebView *)view {
    [self.documents removeObjectForKey:view];
    if (self.owner == view) [self endAccess];
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    [self.documents objectForKey:view].provisional = navigation ?: NSNull.null;
    if (self.owner == view) [self endAccess];
}

- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation
      withError:(NSError *)error {
    // A superseded navigation can fail after its successor has started.
    VeinPermissionDocument *document = [self.documents objectForKey:view];
    if (document.provisional == (navigation ?: NSNull.null)) document.provisional = nil;
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    [self invalidateDocument:view];
    // view.URL can already reflect a later, still provisional request.
    VeinTrust *trust = [self.browser featureOfClass:VeinTrust.class];
    NSString *origin = PageOrigin([trust committedURLForWebView:view]);
    if (!origin) return;
    VeinPermissionDocument *document = [VeinPermissionDocument new];
    document.origin = origin;
    [self.documents setObject:document forKey:view];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [self invalidateDocument:view];
}

- (BOOL)canTransferWebView:(WKWebView *)view {
    // Include the interval between permission grant and the first KVO update.
    return !ActiveDevices(view) && !(self.owner == view && (self.starting || self.prompt));
}

- (void)stopObserving:(WKWebView *)view {
    [view removeObserver:self forKeyPath:@"cameraCaptureState" context:&CaptureObserver];
    [view removeObserver:self forKeyPath:@"microphoneCaptureState" context:&CaptureObserver];
}

- (void)transferWebView:(WKWebView *)view toFeature:(VeinPermissions *)destination {
    [self stopObserving:view];
    VeinMoveRecord(self.documents, destination.documents, view);
    [destination configureWebView:view];
}

- (void)willCloseWebView:(WKWebView *)view {
    [self invalidateDocument:view];
    [self stopObserving:view];
}

- (void)windowWillClose {
    [self endAccess];
    [windows removeObject:self];
    if (self.manager) [self.browser.window endSheet:self.manager.window returnCode:NSModalResponseCancel];
}
@end
