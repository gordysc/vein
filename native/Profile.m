#import "Profile.h"
#import "Trust.h"
#import <fcntl.h>
#import <os/lock.h>
#import <sys/stat.h>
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

static os_unfair_lock profileLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary *cachedProfile;
static struct stat cachedStat;
static BOOL hasCachedStat;

static NSError *profileError(NSString *message) {
    // File and serialization errors can contain paths, keys or record contents.
    return [NSError errorWithDomain:@"org.gordysc.vein.profile" code:1
                          userInfo:@{NSLocalizedDescriptionKey: message}];
}

static BOOL statMatches(const struct stat *a, const struct stat *b) {
    return S_ISREG(a->st_mode) &&
           a->st_dev == b->st_dev &&
           a->st_ino == b->st_ino &&
           a->st_size == b->st_size &&
           a->st_mode == b->st_mode &&
           a->st_uid == b->st_uid &&
           a->st_gid == b->st_gid &&
           a->st_gen == b->st_gen &&
           a->st_mtimespec.tv_sec == b->st_mtimespec.tv_sec &&
           a->st_mtimespec.tv_nsec == b->st_mtimespec.tv_nsec &&
           a->st_ctimespec.tv_sec == b->st_ctimespec.tv_sec &&
           a->st_ctimespec.tv_nsec == b->st_ctimespec.tv_nsec;
}

static void invalidateCache(void) {
    cachedProfile = nil;
    hasCachedStat = NO;
}

static void updateCache(NSDictionary *profile, const struct stat *st) {
    if (profile && st && S_ISREG(st->st_mode)) {
        cachedProfile = profile;
        cachedStat = *st;
        hasCachedStat = YES;
    } else {
        invalidateCache();
    }
}

static id freezePropertyList(id value) {
    if ([value isKindOfClass:NSArray.class]) {
        NSArray *array = value;
        NSUInteger count = array.count;
        if (!count) return @[];
        NSMutableArray *frozen = nil;
        for (NSUInteger i = 0; i < count; i++) {
            id item = array[i];
            id copy = freezePropertyList(item);
            if (copy != item && !frozen) {
                frozen = [NSMutableArray arrayWithCapacity:count];
                for (NSUInteger j = 0; j < i; j++) [frozen addObject:array[j]];
            }
            if (frozen) [frozen addObject:copy];
        }
        return frozen ? [frozen copy] : [array copy];
    }
    if ([value isKindOfClass:NSDictionary.class]) {
        NSDictionary *dict = value;
        if (!dict.count) return @{};
        NSMutableDictionary *frozen = nil;
        for (id k in dict) {
            id item = dict[k];
            id keyCopy = [k copy];
            id itemCopy = freezePropertyList(item);
            if (keyCopy != k || itemCopy != item) {
                if (!frozen) frozen = [dict mutableCopy];
                if (keyCopy != k) [frozen removeObjectForKey:k];
                frozen[keyCopy] = itemCopy;
            }
        }
        return frozen ? [frozen copy] : [dict copy];
    }
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSData.class]) {
        return [value copy];
    }
    return value;
}

static BOOL commit(NSDictionary *profile, BOOL migrating, BOOL validateAll, NSError **error) {
    if (validateAll &&
        ![NSPropertyListSerialization propertyList:profile isValidForFormat:NSPropertyListBinaryFormat_v1_0]) {
        invalidateCache();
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
        struct stat st;
        if (stat(file.fileSystemRepresentation, &st) == 0) {
            updateCache(profile, &st);
        } else {
            invalidateCache();
        }
        return YES;
    }
    invalidateCache();
    if (error) {
        BOOL full = [failure.domain isEqual:NSCocoaErrorDomain] && failure.code == NSFileWriteOutOfSpaceError;
        *error = profileError(full ? @"Vein could not save the profile. Free up disk space and try again." :
                              @"Vein could not save the profile. Check available space and permissions.");
    }
    return NO;
}

static NSDictionary *readProfile(NSError **error) {
    const char *path = file.fileSystemRepresentation;
    struct stat beforeStat;
    BOOL haveBefore = (path != NULL && stat(path, &beforeStat) == 0);
    if (cachedProfile && hasCachedStat && identifier != nil &&
        haveBefore && statMatches(&beforeStat, &cachedStat)) {
        return cachedProfile;
    }
    invalidateCache();

    NSError *failure;
    NSData *bytes = [NSData dataWithContentsOfURL:file options:0 error:&failure];
    BOOL missing = [failure.domain isEqual:NSCocoaErrorDomain] && failure.code == NSFileReadNoSuchFileError;
    BOOL hasRecovery = [NSFileManager.defaultManager fileExistsAtPath:recovery.path];
    if (missing && !hasRecovery && vein_profile_can_open(true, identifier != nil, 0)) {
        NSUUID *fresh = NSUUID.UUID;
        NSDictionary *profile = @{@"version": @(vein_profile_version()),
                                  @"store": fresh.UUIDString, @"records": @{}};
        if (!commit(profile, NO, YES, error)) return nil;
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
                NSDictionary *migrated = [updated copy];
                if (!commit(migrated, YES, YES, error)) return nil;
                identifier = saved;
                return migrated;
            } else if (!vein_profile_can_open(false, identifier != nil, schema)) {
                if (error) *error = profileError(@"Vein cannot use this profile version. "
                                                 "Quit Vein and reopen it with a compatible version.");
                return nil;
            }
            identifier = saved;
            struct stat afterStat;
            if (haveBefore && stat(path, &afterStat) == 0 && statMatches(&beforeStat, &afterStat)) {
                updateCache(profile, &afterStat);
            }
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

static BOOL writeRecord(id value, NSString *key, NSError **error) {
    NSDictionary *current = readProfile(error);
    if (!current) return NO;
    if (value && (![key isKindOfClass:NSString.class] ||
                  ![NSPropertyListSerialization propertyList:value
                                              isValidForFormat:NSPropertyListBinaryFormat_v1_0])) {
        if (error) *error = profileError(@"Vein cannot save this type of record.");
        return NO;
    }
    NSMutableDictionary *records = [current[@"records"] mutableCopy];
    if (value) {
        records[[key copy]] = freezePropertyList(value);
    } else {
        [records removeObjectForKey:key];
    }
    NSMutableDictionary *profile = [current mutableCopy];
    profile[@"records"] = [records copy];
    return commit([profile copy], NO, NO, error);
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
    if (!readProfile(&failure)) {
        invalidateCache();
        close(fd);
    }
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
    os_unfair_lock_lock(&profileLock);
    NSDictionary *profile = readProfile(error);
    id value = profile ? profile[@"records"][key] : nil;
    os_unfair_lock_unlock(&profileLock);
    return value;
}

+ (BOOL)setObject:(id)value forKey:(NSString *)key error:(NSError **)error {
    if (![self prepare:error]) return NO;
    os_unfair_lock_lock(&profileLock);
    BOOL ok = writeRecord(value, key, error);
    os_unfair_lock_unlock(&profileLock);
    return ok;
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
