#import "Profile.h"
#import "Trust.h"
#import <fcntl.h>
#import <unistd.h>

extern uint64_t vein_profile_version(void);
extern bool vein_profile_can_open(bool missing, bool alreadyOpen, uint64_t version);
extern bool vein_profile_can_migrate(bool alreadyOpen, uint64_t version);

// One process owns the profile, including the corresponding WebKit store.
// Lock a separate file because atomic writes replace the plist's inode.
static NSURL *file;
static NSURL *recovery;
static NSUUID *identifier;
static NSError *openError;
static WKWebsiteDataStore *store;
static BOOL usedPersistentSite;

static NSError *profileError(NSString *message) {
    // File and serialization errors can contain paths, keys or record contents.
    return [NSError errorWithDomain:@"org.gordysc.vein.profile" code:1
                          userInfo:@{NSLocalizedDescriptionKey: message}];
}

static BOOL commit(NSDictionary *profile, BOOL migrating, NSError **error) {
    if (![NSPropertyListSerialization propertyList:profile isValidForFormat:NSPropertyListBinaryFormat_v1_0]) {
        if (error) *error = profileError(@"Vein cannot save this type of record.");
        return NO;
    }
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:profile
                       format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    // Migration only changes the envelope. Keep the V1 mirror until the
    // primary is replaced. Ordinary writes may delete browsing records,
    // so they must remove the old mirror first.
    NSError *failure = nil;
    if (data && (migrating || unlink(recovery.fileSystemRepresentation) == 0 || errno == ENOENT) &&
        [data writeToURL:file options:NSDataWritingAtomic error:&failure]) {
        // A full disk can prevent this extra copy, even after a successful
        // commit. Only offer it when it exists.
        [data writeToURL:recovery options:NSDataWritingAtomic error:nil];
        return YES;
    }
    if (error) {
        BOOL full = [failure.domain isEqual:NSCocoaErrorDomain] && failure.code == NSFileWriteOutOfSpaceError;
        *error = profileError(full ? @"Vein could not save the profile. Free up disk space and try again." :
                              @"Vein could not save the profile. Check available space and permissions.");
    }
    return NO;
}

static NSDictionary *readProfile(NSError **error) {
    NSError *failure;
    NSData *bytes = [NSData dataWithContentsOfURL:file options:0 error:&failure];
    BOOL missing = [failure.domain isEqual:NSCocoaErrorDomain] && failure.code == NSFileReadNoSuchFileError;
    BOOL hasRecovery = [NSFileManager.defaultManager fileExistsAtPath:recovery.path];
    if (missing && !hasRecovery && vein_profile_can_open(true, identifier != nil, 0)) {
        NSUUID *fresh = NSUUID.UUID;
        NSDictionary *profile = @{@"version": @(vein_profile_version()),
                                  @"store": fresh.UUIDString, @"records": @{}};
        if (!commit(profile, NO, error)) return nil;
        identifier = fresh;
        return profile;
    }

    id profile = bytes ? [NSPropertyListSerialization propertyListWithData:bytes
                                  options:NSPropertyListImmutable format:NULL error:nil] : nil;
    if ([profile isKindOfClass:NSDictionary.class]) {
        id version = profile[@"version"];
        id uuid = profile[@"store"];
        NSUUID *saved = [uuid isKindOfClass:NSString.class] ? [[NSUUID alloc] initWithUUIDString:uuid] : nil;
        BOOL integer = [version isKindOfClass:NSNumber.class] &&
                       CFGetTypeID((__bridge CFTypeRef)version) == CFNumberGetTypeID() &&
                       !CFNumberIsFloatType((__bridge CFNumberRef)version);
        // WebKit rejects the all-zero identifier. Never switch stores mid-session.
        BOOL validStore = saved && ![saved.UUIDString isEqual:@"00000000-0000-0000-0000-000000000000"] &&
                          (!identifier || [identifier isEqual:saved]);
        if (validStore && [profile[@"records"] isKindOfClass:NSDictionary.class] && integer) {
            uint64_t schema = [version unsignedLongLongValue];
            if (vein_profile_can_migrate(identifier != nil, schema)) {
                NSMutableDictionary *updated = [profile mutableCopy];
                updated[@"version"] = @(vein_profile_version());
                if (!commit(updated, YES, error)) return nil;
                profile = updated;
            } else if (!vein_profile_can_open(false, identifier != nil, schema)) {
                if (error) *error = profileError(@"Vein cannot use this profile version. "
                                                 "Quit Vein and reopen it with a compatible version.");
                return nil;
            }
            identifier = saved;
            return profile;
        }
    }
    if (error) {
        *error = profileError(hasRecovery ?
            @"Vein cannot read profile.plist. Try a compatible version first. To recover, quit Vein and open "
             "Library/Application Support/Vein in your home folder. Move profile.plist aside and copy "
             "recovery.plist to profile.plist." :
            @"Vein cannot read profile.plist in your home folder’s Library/Application Support/Vein. "
             "Use a compatible version or restore the file from a backup.");
    }
    return nil;
}

static NSError *openProfile(void) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *support = [manager URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                            appropriateForURL:nil create:YES error:nil];
    NSURL *directory = [support URLByAppendingPathComponent:@"Vein" isDirectory:YES];
    if (!directory || ![manager createDirectoryAtURL:directory withIntermediateDirectories:YES
                         attributes:@{NSFilePosixPermissions: @0700} error:nil]) {
        return profileError(@"Vein could not open Application Support. Check permissions.");
    }
    NSURL *lock = [directory URLByAppendingPathComponent:@"profile.lock"];
    int fd = open(lock.fileSystemRepresentation, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return profileError(@"Vein could not lock the profile. Close any other copies of Vein and try again.");

    file = [directory URLByAppendingPathComponent:@"profile.plist"];
    recovery = [directory URLByAppendingPathComponent:@"recovery.plist"];
    NSError *failure;
    if (!readProfile(&failure)) close(fd);
    // On success the kernel releases the lock on process exit, even on crash.
    return failure;
}

@interface VeinProfile () <VeinNavigationObserver>
@end

@implementation VeinProfile {
    __weak VeinBrowser *_browser;
}
VEIN_FEATURE(VeinProfile)

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    if (usedPersistentSite || !view.configuration.websiteDataStore.persistent) return;
    VeinTrust *trust = [_browser featureOfClass:VeinTrust.class];
    if ([trust committedURLForWebView:view]) usedPersistentSite = YES;
}

+ (NSTimeInterval)shutdownGrace {
    // macOS 15 WebKit batches localStorage writes and has no public flush.
    // Immediate quit tests lost deletions at 250 ms but passed at 500 ms.
    // Leave a margin without inspecting storage contents or cookies.
    return usedPersistentSite ? 0.75 : 0;
}

+ (BOOL)prepare:(NSError **)error {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ openError = openProfile(); });
    if (error) *error = openError;
    return !openError;
}

+ (id)objectForKey:(NSString *)key error:(NSError **)error {
    if (![self prepare:error]) return nil;
    return readProfile(error)[@"records"][key];
}

+ (BOOL)setObject:(id)value forKey:(NSString *)key error:(NSError **)error {
    if (![self prepare:error]) return NO;
    NSMutableDictionary *profile = [readProfile(error) mutableCopy];
    if (!profile) return NO;
    NSMutableDictionary *records = [profile[@"records"] mutableCopy];
    records[key] = value;
    profile[@"records"] = records;
    return commit(profile, NO, error);
}

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    self = [super init];
    if (!self) return nil;
    _browser = browser;
    if (!store) {
        if ([VeinProfile prepare:NULL]) {
            store = [WKWebsiteDataStore dataStoreForIdentifier:identifier];
        } else {
            store = WKWebsiteDataStore.nonPersistentDataStore;
            dispatch_async(dispatch_get_main_queue(), ^{
                NSAlert *alert = [NSAlert new];
                alert.messageText = @"Vein is using a temporary profile";
                alert.informativeText = [openError.localizedDescription stringByAppendingString:
                    @" Changes and site sessions will not be saved. Relaunch Vein to try again."];
                [alert beginSheetModalForWindow:browser.window completionHandler:nil];
            });
        }
    }
    return self;
}

- (void)configureWebViewConfiguration:(WKWebViewConfiguration *)configuration {
    // New windows start with a temporary store until this hook runs.
    configuration.websiteDataStore = store;
}
@end
