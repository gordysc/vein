#import "ClearData.h"
#import "History.h"
#import "Menus.h"
#import "Permissions.h"
#import "Session.h"

typedef NS_OPTIONS(uint8_t, VeinClearCategory) {
    History = 1, Storage = 2, Cache = 4, Permissions = 8, Recovery = 16
};

extern uint8_t vein_clear_plan(uint8_t selected, bool site, bool confirmed, bool persistent);
extern bool vein_clear_site_matches(const char *host, size_t hostLength,
                                    const char *site, size_t siteLength);

static NSString *CategoryName(VeinClearCategory category) {
    switch (category) {
        case History: return @"Browsing history";
        case Storage: return @"Cookies and site storage";
        case Cache: return @"Cached images and files";
        case Permissions: return @"Site permissions";
        case Recovery: return @"Session recovery and recently closed tabs";
        default: return nil;
    }
}

static NSString *CategoryList(VeinClearCategory categories) {
    NSMutableArray *names = [NSMutableArray array];
    for (uint8_t bit = History; bit <= Recovery; bit <<= 1) {
        if (categories & bit) [names addObject:CategoryName(bit)];
    }
    return [names componentsJoinedByString:@"\n"];
}

// Cache Storage is script-managed site data. Clearing the browser's HTTP
// cache alone must leave offline site state and sign-ins intact.
static NSSet *DataTypes(VeinClearCategory categories) {
    NSMutableSet *types = [NSMutableSet set];
    if (categories & Cache) {
        [types addObjectsFromArray:@[WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]];
    }
    if (categories & Storage) {
        [types addObjectsFromArray:@[
            WKWebsiteDataTypeCookies, WKWebsiteDataTypeSessionStorage,
            WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeIndexedDBDatabases,
            WKWebsiteDataTypeWebSQLDatabases, WKWebsiteDataTypeFileSystem,
            WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeServiceWorkerRegistrations,
            WKWebsiteDataTypeMediaKeys, WKWebsiteDataTypeHashSalt
        ]];
    }
    if (categories & History) {
        [types addObject:WKWebsiteDataTypeSearchFieldRecentSearches];
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
        if (@available(macOS 26.0, *)) [types addObject:WKWebsiteDataTypeScreenTime];
#endif
    }
    return types;
}

static BOOL SiteMatches(NSString *host, NSString *site) {
    return vein_clear_site_matches(host.UTF8String, [host lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
                                   site.UTF8String, [site lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
}

static NSSet *PermissionOrigins(void) {
    NSError *error = nil;
    NSDictionary *decisions = [VeinPermissions decisionsWithError:&error];
    if (!decisions) return nil;
    return [[VeinPermissions activeOrigins] setByAddingObjectsFromArray:decisions.allKeys];
}

// A file URL can appear as a localized description instead of a host.
// Only offer web hosts and use the same canonical form as saved permissions.
static NSString *RecordHost(WKWebsiteDataRecord *record) {
    NSString *name = record.displayName;
    if (!name.length) return nil;
    NSURL *url = [NSURL URLWithString:[@"https://" stringByAppendingString:name]
              encodingInvalidCharacters:NO];
    if (!url.host.length || url.user || url.password || url.port ||
        url.path.length || url.query || url.fragment) return nil;
    return url.host.lowercaseString;
}

static BOOL HostMatchesGroupedSite(NSString *host, NSDictionary<NSString *, NSNumber *> *sites) {
    if (!host.length) return NO;
    if ([sites[host] boolValue]) return YES;
    NSUInteger length = host.length;
    NSRange search = NSMakeRange(0, length);
    while (search.length > 0) {
        NSRange dot = [host rangeOfString:@"." options:NSLiteralSearch range:search];
        if (dot.location == NSNotFound) break;
        NSUInteger next = dot.location + 1;
        if (next >= length) break;
        if ([sites[[host substringFromIndex:next]] boolValue]) return YES;
        search = NSMakeRange(next, length - next);
    }
    return NO;
}

// Only WebKit supplies a public-suffix-aware domain boundary. Remember that
// scope even if the last record expires before the user confirms.
static NSDictionary *Sites(NSArray<WKWebsiteDataRecord *> *records, NSSet *origins) {
    NSMutableDictionary *sites = [NSMutableDictionary dictionaryWithCapacity:records.count];
    for (WKWebsiteDataRecord *record in records) {
        NSString *domain = RecordHost(record);
        if (domain) sites[domain] = @YES;
    }
    BOOL hasDomains = sites.count > 0;
    for (NSString *origin in origins) {
        NSString *host = [NSURL URLWithString:origin].host.lowercaseString;
        if (!host.length) continue;
        if (!hasDomains || !HostMatchesGroupedSite(host, sites)) sites[host] = @NO;
    }
    return sites;
}

static NSArray *MatchingRecords(NSArray<WKWebsiteDataRecord *> *records, NSString *site) {
    if (!site) return records;
    NSMutableArray *matches = [NSMutableArray array];
    for (WKWebsiteDataRecord *record in records) {
        if ([RecordHost(record) isEqual:site]) [matches addObject:record];
    }
    return matches;
}

static BOOL ClearPermissions(NSString *site, BOOL grouped) {
    NSError *error = nil;
    if (!site) return [VeinPermissions resetOrigins:nil error:&error];
    NSSet *origins = PermissionOrigins();
    if (!origins) return NO;
    NSMutableSet *matches = [NSMutableSet set];
    for (NSString *origin in origins) {
        NSString *host = [NSURL URLWithString:origin].host.lowercaseString;
        if (grouped ? SiteMatches(host, site) : [host isEqual:site]) [matches addObject:origin];
    }
    return [VeinPermissions resetOrigins:matches error:&error];
}

@interface VeinClearData ()
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) BOOL fetchingSites;
@property(nonatomic, copy) dispatch_block_t restoreFocus;
@property(nonatomic) NSArray<NSButton *> *choices;
@property(nonatomic) NSButton *nextButton;
@property(nonatomic) NSPopUpButton *scope;
@property(nonatomic) uint8_t selected;
@property(nonatomic) NSPanel *progress;
@end

@implementation VeinClearData
VEIN_FEATURE(VeinClearData)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        VeinAddMenuItem(VeinMenu(browser, @"Vein"), @"Clear Browsing Data…", @"", 0,
                        self, @selector(showClearData:));
    }
    return self;
}

- (BOOL)canPresentChooser {
    NSWindow *window = self.browser.window;
    return window && !window.miniaturized && !window.attachedSheet &&
           self.browser.webView.configuration.websiteDataStore.isPersistent;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return !self.fetchingSites && !self.restoreFocus && [self canPresentChooser];
}

- (void)finish {
    dispatch_block_t restore = self.restoreFocus;
    self.restoreFocus = nil;
    self.choices = nil;
    self.scope = nil;
    self.nextButton = nil;
    if (restore) restore();
}

- (BOOL)windowShouldClose {
    // The app delegate also consults this hook before quitting.
    return self.progress == nil;
}

- (void)windowWillClose {
    self.browser = nil;
    self.restoreFocus = nil;
}

- (void)reportFailures:(uint8_t)failed {
    if (!self.browser) return;
    [self.browser.window endSheet:self.progress];
    self.progress = nil;
    NSAlert *result = [NSAlert new];
    if (failed) {
        result.messageText = @"Some data still needs attention";
        result.informativeText = [NSString stringWithFormat:
            @"Close open pages, check that Vein can save changes, then try clearing these categories again.\n\n%@",
            CategoryList(failed)];
    } else {
        result.messageText = @"Browsing data cleared";
        result.informativeText = @"Open pages can save new data. Reload them to see changes.";
    }
    [result beginSheetModalForWindow:self.browser.window completionHandler:^(NSModalResponse response) {
        [self finish];
    }];
}

// WebKit has no error callback. Verify only the requested sites and types.
// A disk cache write can land after removal. Retry those exact records once
// without deleting freshly written cookies, storage, or another site's data.
- (void)verifyWebData:(uint8_t)plan site:(NSString *)site store:(WKWebsiteDataStore *)store
             failures:(uint8_t)failed retryDiskCache:(BOOL)retry {
    [store fetchDataRecordsOfTypes:DataTypes(plan) completionHandler:^(NSArray *remaining) {
        uint8_t issues = failed;
        NSMutableArray *disk = [NSMutableArray array];
        NSSet *historyTypes = (plan & History) ? DataTypes(History) : nil;
        NSSet *storageTypes = (plan & Storage) ? DataTypes(Storage) : nil;
        NSSet *cacheTypes = (plan & Cache) ? DataTypes(Cache) : nil;
        for (WKWebsiteDataRecord *record in MatchingRecords(remaining, site)) {
            NSSet *recordTypes = record.dataTypes;
            if (retry && (plan & Cache) && [recordTypes containsObject:WKWebsiteDataTypeDiskCache]) {
                [disk addObject:record];
            }
            if (historyTypes && !(issues & History) && [recordTypes intersectsSet:historyTypes]) issues |= History;
            if (storageTypes && !(issues & Storage) && [recordTypes intersectsSet:storageTypes]) issues |= Storage;
            if (cacheTypes && !(issues & Cache) && [recordTypes intersectsSet:cacheTypes]) issues |= Cache;
        }
        if (disk.count) {
            [store removeDataOfTypes:[NSSet setWithObject:WKWebsiteDataTypeDiskCache]
                      forDataRecords:disk completionHandler:^{
                [self verifyWebData:plan site:site store:store failures:failed retryDiskCache:NO];
            }];
        } else {
            [self reportFailures:issues];
        }
    }];
}

- (void)removeWebData:(uint8_t)plan site:(NSString *)site store:(WKWebsiteDataStore *)store
              records:(NSArray *)matches failures:(uint8_t)failed {
    NSSet *types = DataTypes(plan);
    if (!types.count) {
        [self reportFailures:failed];
        return;
    }
    dispatch_block_t verify = ^{
        [self verifyWebData:plan site:site store:store failures:failed retryDiskCache:YES];
    };
    if (site) {
        [store removeDataOfTypes:types forDataRecords:matches completionHandler:verify];
    } else {
        [store removeDataOfTypes:types modifiedSince:NSDate.distantPast completionHandler:verify];
    }
}

- (void)clear:(uint8_t)plan site:(NSString *)site grouped:(BOOL)grouped store:(WKWebsiteDataStore *)store {
    self.progress = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 320, 64)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    NSTextField *message = [NSTextField labelWithString:@"Clearing browsing data…"];
    message.alignment = NSTextAlignmentCenter;
    message.frame = NSMakeRect(10, 20, 300, 24);
    [self.progress.contentView addSubview:message];
    [self.browser.window beginSheet:self.progress completionHandler:nil];

    uint8_t failed = 0;
    if ((plan & Permissions) && !ClearPermissions(site, grouped)) failed |= Permissions;
    if (site) {
        // Re-fetch after confirmation so records created while the chooser
        // was open are included. Never widen a missing site to all sites.
        [store fetchDataRecordsOfTypes:DataTypes(plan) completionHandler:^(NSArray *records) {
            NSArray *matches = MatchingRecords(records, site);
            [self removeWebData:plan site:site store:store records:matches failures:failed];
        }];
        return;
    }

    NSError *error = nil;
    if ((plan & History) && ![VeinHistory clearHistoryWithError:&error]) failed |= History;
    VeinSession *session = [self.browser featureOfClass:VeinSession.class];
    if ((plan & Recovery) && ![session clearRecoveryData:&error]) failed |= Recovery;
    [self removeWebData:plan site:nil store:store records:nil failures:failed];
}

- (void)confirm:(NSString *)site store:(WKWebsiteDataStore *)store {
    NSAlert *alert = [NSAlert new];
    alert.messageText = site ? [NSString stringWithFormat:@"Reset %@?", site]
                             : @"Clear selected data for all sites?";
    uint8_t plan = vein_clear_plan(self.selected, site != nil, true, store.isPersistent);
    BOOL grouped = [self.scope.selectedItem.representedObject boolValue];
    NSString *warning = @"";
    if (site) {
        warning = grouped ? @"This can sign you out of this site, including subdomains grouped by WebKit. "
                          : @"This can sign you out of this host. ";
    } else if (plan & Storage) {
        warning = @"This can sign you out of websites and remove offline data. ";
    }
    alert.informativeText = [NSString stringWithFormat:
        @"%@Bookmarks and downloaded files will stay. This permanently removes all of the following.\n\n%@",
        warning, CategoryList(plan)];
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:site ? @"Reset Site" : @"Clear Data"].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:self.browser.window completionHandler:^(NSModalResponse response) {
        uint8_t confirmed = vein_clear_plan(self.selected, site != nil,
            response == NSAlertSecondButtonReturn, store.isPersistent);
        if (confirmed && self.browser) [self clear:confirmed site:site grouped:grouped store:store];
        else [self finish];
    }];
}

- (void)updateSelection:(id)sender {
    BOOL reset = self.scope.indexOfSelectedItem > 0;
    if (sender != self.scope) {
        self.selected = 0;
        for (NSButton *choice in self.choices) {
            if (choice.state == NSControlStateValueOn) self.selected |= choice.tag;
        }
    }
    uint8_t plan = vein_clear_plan(self.selected, reset, true, true);
    for (NSButton *choice in self.choices) {
        choice.enabled = !reset;
        choice.state = (plan & choice.tag) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    self.nextButton.enabled = plan != 0;
    self.nextButton.title = reset ? @"Reset Site…" : @"Clear Selected…";
}

- (void)presentSites:(NSDictionary *)sites permissionError:(BOOL)error store:(WKWebsiteDataStore *)store {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Clear Browsing Data";
    alert.informativeText = @"Choose data to clear for all time, or select one site to reset its data and permissions. Browsing history includes recovery and recently closed tabs.";
    self.scope = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.scope.accessibilityLabel = @"Site";
    [self.scope addItemWithTitle:@"All sites"];
    for (NSString *host in [sites.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [self.scope addItemWithTitle:host];
        self.scope.lastItem.representedObject = sites[host];
    }
    self.scope.target = self;
    self.scope.action = @selector(updateSelection:);
    NSStackView *stack = [NSStackView stackViewWithViews:@[self.scope]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    [self.scope.widthAnchor constraintEqualToConstant:300].active = YES;
    NSMutableArray *choices = [NSMutableArray array];
    for (uint8_t bit = History; bit <= Permissions; bit <<= 1) {
        NSButton *choice = [NSButton checkboxWithTitle:CategoryName(bit) target:self
                                                action:@selector(updateSelection:)];
        choice.tag = bit;
        [choices addObject:choice];
        [stack addArrangedSubview:choice];
    }
    if (error) [stack addArrangedSubview:[NSTextField labelWithString:@"Couldn’t load site permissions."]];
    self.choices = choices;
    self.selected = 0;
    [alert addButtonWithTitle:@"Cancel"];
    self.nextButton = [alert addButtonWithTitle:@"Clear Selected…"];
    [self updateSelection:self.scope];
    stack.frame = (NSRect){NSZeroPoint, stack.fittingSize};
    alert.accessoryView = stack;
    [alert beginSheetModalForWindow:self.browser.window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertSecondButtonReturn || !self.browser) {
            [self finish];
            return;
        }
        NSString *site = self.scope.indexOfSelectedItem > 0 ? self.scope.titleOfSelectedItem : nil;
        [self confirm:site store:store];
    }];
}

+ (NSDictionary *)sitesForRecords:(NSArray<WKWebsiteDataRecord *> *)records origins:(NSSet *)origins {
    return Sites(records, origins);
}

- (void)showClearData:(id)sender {
    WKWebsiteDataStore *store = self.browser.webView.configuration.websiteDataStore;
    if (![self validateMenuItem:sender]) return;
    self.fetchingSites = YES;
    [store fetchDataRecordsOfTypes:DataTypes(Storage | Cache) completionHandler:^(NSArray *records) {
        self.fetchingSites = NO;
        if (![self canPresentChooser]) return;
        // Capture any edits made while the window was waiting for WebKit.
        self.restoreFocus = VeinCaptureFocus(self.browser);
        NSSet *origins = PermissionOrigins();
        [self presentSites:[VeinClearData sitesForRecords:records origins:origins]
           permissionError:!origins store:store];
    }];
}
@end
