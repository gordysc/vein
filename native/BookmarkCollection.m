#import "BookmarkCollection.h"
#import "Profile.h"
#import "Trust.h"

extern bool vein_bookmark_destination(const char *, size_t, bool, bool, int64_t);

static NSString *const Key = @"bookmarks.items.v1";
#define UTF8(s) (s).UTF8String, [(s) lengthOfBytesUsingEncoding:NSUTF8StringEncoding]

// NSURL's automatic repair of mixed escaped and unescaped input varies
// between macOS versions. Leave the authority (including IPv6 and IDNA)
// to Foundation and encode only the resource, preserving existing escapes.
static NSURL *ParseBookmarkURL(NSString *text) {
    NSRange scheme = [text rangeOfString:@"://"];
    if (scheme.location == NSNotFound) return nil;
    NSUInteger start = NSMaxRange(scheme);
    NSRange delimiter = [text rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/?#"]
                                               options:0 range:NSMakeRange(start, text.length - start)];
    if (delimiter.location == NSNotFound) return [NSURL URLWithString:text];
    NSString *resource = [text substringFromIndex:delimiter.location];
    if (![resource containsString:@"["] && ![resource containsString:@"]"]) {
        NSURL *url = [NSURL URLWithString:text encodingInvalidCharacters:NO];
        if (url) return url;
    }
    NSURL *origin = [NSURL URLWithString:[text substringToIndex:delimiter.location]];
    if (!origin) return nil;
    // Only %HH triplets and the first fragment delimiter are structural.
    resource = [resource stringByReplacingOccurrencesOfString:@"%(?![0-9a-fA-F]{2})" withString:@"%25"
                                                     options:NSRegularExpressionSearch range:NSMakeRange(0, resource.length)];
    NSRange fragment = [resource rangeOfString:@"#"];
    if (fragment.location != NSNotFound) {
        NSUInteger after = NSMaxRange(fragment);
        resource = [resource stringByReplacingOccurrencesOfString:@"#" withString:@"%23"
                                                         options:0 range:NSMakeRange(after, resource.length - after)];
    }
    NSMutableCharacterSet *allowed = [NSCharacterSet.URLQueryAllowedCharacterSet mutableCopy];
    [allowed addCharactersInString:@"%#"];
    [allowed removeCharactersInString:@"[]"];
    NSString *encoded = [resource stringByAddingPercentEncodingWithAllowedCharacters:allowed];
    if (!encoded) return nil;
    return [NSURL URLWithString:[origin.absoluteString stringByAppendingString:encoded] encodingInvalidCharacters:NO];
}

NSURL *VeinBookmarkDestination(NSString *text) {
    if (!text.length ||
        [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
    // Backslashes can change authority or path boundaries in WebKit.
    // In a query or fragment they are data.
    NSRange backslash = [text rangeOfString:@"\\"];
    if (backslash.location != NSNotFound) {
        NSCharacterSet *suffix = [NSCharacterSet characterSetWithCharactersInString:@"?#"];
        if (backslash.location < [text rangeOfCharacterFromSet:suffix].location) return nil;
        text = [text stringByReplacingOccurrencesOfString:@"\\" withString:@"%5C"];
    }
    NSURL *parsed = ParseBookmarkURL(text);
    if (!parsed) return nil;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:parsed resolvingAgainstBaseURL:NO];
    if (!parts.port && parts.rangeOfPort.length) return nil;
    NSString *scheme = parts.scheme.lowercaseString;
    if (!vein_bookmark_destination(UTF8(scheme), parts.host.length > 0,
                                   parts.user || parts.password, parts.port ? parts.port.longLongValue : -1)) return nil;
    parts.scheme = scheme;
    parts.host = parts.host.lowercaseString;
    if (([scheme isEqual:@"http"] && parts.port.integerValue == 80) ||
        ([scheme isEqual:@"https"] && parts.port.integerValue == 443)) parts.port = nil;
    if (!parts.percentEncodedPath.length) parts.path = @"/";
    return [VeinTrust isWebURL:parts.URL] ? parts.URL : nil;
}

static inline BOOL IsHexDigit(uint8_t c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

// Conservative RFC 3986 check for already-canonical ASCII http(s) URLs.
// Any uppercase scheme/host, default/invalid/leading-zero port, userinfo,
// IPv6, IDNA/punycode (xn--), empty path, invalid %HH, double #, bracket,
// backslash, control char, or non-ASCII falls back to VeinBookmarkDestination.
static BOOL IsCanonicalBookmarkURLASCII(const uint8_t *s, size_t len) {
    static const uint8_t kResource[128] = {
        ['!'] = 1, ['$'] = 1, ['&'] = 1, ['\''] = 1, ['('] = 1, [')'] = 1,
        ['*'] = 1, ['+'] = 1, [','] = 1, ['-'] = 1, ['.'] = 1, ['/'] = 1,
        ['0'] = 1, ['1'] = 1, ['2'] = 1, ['3'] = 1, ['4'] = 1, ['5'] = 1,
        ['6'] = 1, ['7'] = 1, ['8'] = 1, ['9'] = 1, [':'] = 1, [';'] = 1,
        ['='] = 1, ['@'] = 1,
        ['A'] = 1, ['B'] = 1, ['C'] = 1, ['D'] = 1, ['E'] = 1, ['F'] = 1,
        ['G'] = 1, ['H'] = 1, ['I'] = 1, ['J'] = 1, ['K'] = 1, ['L'] = 1,
        ['M'] = 1, ['N'] = 1, ['O'] = 1, ['P'] = 1, ['Q'] = 1, ['R'] = 1,
        ['S'] = 1, ['T'] = 1, ['U'] = 1, ['V'] = 1, ['W'] = 1, ['X'] = 1,
        ['Y'] = 1, ['Z'] = 1, ['_'] = 1,
        ['a'] = 1, ['b'] = 1, ['c'] = 1, ['d'] = 1, ['e'] = 1, ['f'] = 1,
        ['g'] = 1, ['h'] = 1, ['i'] = 1, ['j'] = 1, ['k'] = 1, ['l'] = 1,
        ['m'] = 1, ['n'] = 1, ['o'] = 1, ['p'] = 1, ['q'] = 1, ['r'] = 1,
        ['s'] = 1, ['t'] = 1, ['u'] = 1, ['v'] = 1, ['w'] = 1, ['x'] = 1,
        ['y'] = 1, ['z'] = 1, ['~'] = 1,
    };

    if (len < 9) return NO;
    BOOL isHTTPS = NO;
    size_t i = 0;
    if (len >= 10 && memcmp(s, "https://", 8) == 0) {
        isHTTPS = YES;
        i = 8;
    } else if (memcmp(s, "http://", 7) == 0) {
        i = 7;
    } else {
        return NO;
    }

    // Host: lowercase LDH labels (1..63 chars each, total <= 253, no xn-- IDNA prefix).
    size_t hostStart = i;
    size_t labelStart = i;
    while (i < len && s[i] != ':' && s[i] != '/') {
        uint8_t c = s[i];
        if (c == '.') {
            size_t labelLen = i - labelStart;
            if (labelLen == 0 || labelLen > 63 || s[labelStart] == '-' || s[i - 1] == '-') return NO;
            if (labelLen >= 4 && memcmp(s + labelStart, "xn--", 4) == 0) return NO;
            labelStart = i + 1;
        } else if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-')) {
            return NO;
        }
        i++;
    }
    size_t hostLen = i - hostStart;
    size_t lastLabelLen = i - labelStart;
    if (hostLen == 0 || hostLen > 253 || lastLabelLen == 0 || lastLabelLen > 63 ||
        s[labelStart] == '-' || s[i - 1] == '-') return NO;
    if (lastLabelLen >= 4 && memcmp(s + labelStart, "xn--", 4) == 0) return NO;

    // Optional non-default port with no leading zero.
    if (i < len && s[i] == ':') {
        i++;
        if (i >= len || s[i] < '1' || s[i] > '9') return NO;
        uint32_t port = 0;
        size_t digits = 0;
        while (i < len && s[i] >= '0' && s[i] <= '9') {
            if (++digits > 5) return NO;
            port = port * 10 + (uint32_t)(s[i] - '0');
            i++;
        }
        if (port == 0 || port > 65535) return NO;
        if ((isHTTPS && port == 443) || (!isHTTPS && port == 80)) return NO;
    }

    // Must have a non-empty path starting with '/'.
    if (i >= len || s[i] != '/') return NO;

    // Path, optional query, and at most one fragment.
    BOOL inFragment = NO;
    for (; i < len; i++) {
        uint8_t c = s[i];
        if (c >= 128) return NO;
        if (kResource[c]) continue;
        if (c == '?') continue;
        if (c == '#') {
            if (inFragment) return NO;
            inFragment = YES;
            continue;
        }
        if (c == '%') {
            if (i + 2 >= len || !IsHexDigit(s[i + 1]) || !IsHexDigit(s[i + 2])) return NO;
            i += 2;
            continue;
        }
        return NO;
    }
    return YES;
}

NSString *VeinBookmarkDestinationString(NSString *text) {
    NSUInteger len = text.length;
    if (!len) return nil;
    CFStringRef cf = (__bridge CFStringRef)text;
    const char *cstr = CFStringGetCStringPtr(cf, kCFStringEncodingASCII);
    if (cstr) {
        if (IsCanonicalBookmarkURLASCII((const uint8_t *)cstr, len)) return [text copy];
    } else if (len <= 2048) {
        uint8_t stack[2048];
        CFIndex used = 0;
        CFIndex converted = CFStringGetBytes(cf, CFRangeMake(0, (CFIndex)len),
                                             kCFStringEncodingASCII, 0, false,
                                             stack, sizeof(stack), &used);
        if (converted == (CFIndex)len && used == (CFIndex)len &&
            IsCanonicalBookmarkURLASCII(stack, len)) {
            return [text copy];
        }
    }
    NSString *fallback = nil;
    @autoreleasepool {
        fallback = VeinBookmarkDestination(text).absoluteString;
    }
    return fallback;
}

// A bounded parent walk with memoized folder depths checks missing parents,
// cycles and the entire subtree depth after a move, regardless of input order.
static BOOL ValidTree(NSArray<VeinBookmark> *rows) {
    NSMutableDictionary<NSString *, VeinBookmark> *items =
        [NSMutableDictionary dictionaryWithCapacity:rows.count];
    for (VeinBookmark row in rows) {
        if (![row isKindOfClass:NSDictionary.class]) return NO;
        NSString *rowID = row[@"id"];
        NSString *title = row[@"title"];
        NSString *parent = row[@"parent"];
        NSString *url = row[@"url"];
        if (![rowID isKindOfClass:NSString.class] || !rowID.length || items[rowID] ||
            ![title isKindOfClass:NSString.class] || ![parent isKindOfClass:NSString.class] ||
            (url && ![url isKindOfClass:NSString.class])) return NO;
        items[rowID] = row;
    }
    NSMutableDictionary<NSString *, NSNumber *> *depths = [NSMutableDictionary dictionary];
    __unsafe_unretained NSString *trail[VeinBookmarkMaxDepth];
    for (VeinBookmark row in rows) {
        NSUInteger base = row[@"url"] ? 0 : 1;
        NSString *parent = row[@"parent"];
        if (!parent.length) {
            if (base) depths[row[@"id"]] = @1;
            continue;
        }
        NSNumber *cached = depths[parent];
        if (cached) {
            NSUInteger depth = base + cached.unsignedIntegerValue;
            if (depth > VeinBookmarkMaxDepth) return NO;
            if (base) depths[row[@"id"]] = @(depth);
            continue;
        }
        NSUInteger steps = 0;
        NSUInteger ancestorDepth = 0;
        NSString *cursor = parent;
        while (cursor.length) {
            NSNumber *known = depths[cursor];
            if (known) {
                ancestorDepth = known.unsignedIntegerValue;
                break;
            }
            VeinBookmark folder = items[cursor];
            if (!folder || folder[@"url"] || steps >= VeinBookmarkMaxDepth) return NO;
            trail[steps++] = cursor;
            cursor = folder[@"parent"];
        }
        if (base + steps + ancestorDepth > VeinBookmarkMaxDepth) return NO;
        for (NSUInteger i = 0; i < steps; i++) {
            depths[trail[i]] = @(ancestorDepth + (steps - i));
        }
        if (base) depths[row[@"id"]] = @(base + steps + ancestorDepth);
    }
    return YES;
}

NSArray<VeinBookmark> *VeinReadBookmarks(void) {
    NSError *error = nil;
    id records = [VeinProfile objectForKey:Key error:&error];
    if (error) return nil;
    if (!records) return @[];
    if (![records isKindOfClass:NSArray.class]) return nil;
    if (ValidTree(records)) return records;

    // V1 only wrote title/URL pairs. Assign deterministic IDs until the
    // first successful save so two windows see the same snapshot. Reject
    // mixed or damaged records instead of flattening a broken tree.
    NSMutableArray *legacy = [NSMutableArray array];
    for (VeinBookmark row in records) {
        if (![row isKindOfClass:NSDictionary.class] || row.count != 2 ||
            ![row[@"title"] isKindOfClass:NSString.class] || ![row[@"url"] isKindOfClass:NSString.class]) return nil;
        [legacy addObject:@{@"title": row[@"title"], @"url": row[@"url"], @"parent": @"",
                            @"id": [NSString stringWithFormat:@"v1-%lu", (unsigned long)legacy.count]}];
    }
    return legacy.copy;
}

static BOOL Failure(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"org.gordysc.vein.bookmarks" code:1
                                      userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}

BOOL VeinWriteBookmarks(NSArray<VeinBookmark> *expected, NSArray<VeinBookmark> *replacement, NSError **error) {
    NSArray *latest = VeinReadBookmarks();
    if (!latest) return Failure(error, @"Couldn’t read bookmarks. Try again.");
    if (![latest isEqual:expected]) return Failure(error, @"Bookmarks changed. Cancel and try again.");
    if (!ValidTree(replacement)) return Failure(error, @"Choose a valid folder. Folders can be up to 32 levels deep.");
    if (![VeinProfile setObject:replacement forKey:Key error:NULL]) {
        return Failure(error, @"Couldn’t save bookmarks. Check disk space and permissions, then try again.");
    }
    [NSNotificationCenter.defaultCenter postNotificationName:@"VeinBookmarksChanged" object:nil];
    return YES;
}
