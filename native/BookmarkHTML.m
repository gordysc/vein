#import "BookmarkCollection.h"
#import "Menus.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

typedef NS_ENUM(uint8_t, Tag) {
    Invalid, Ignore, Item, List, EndList, Folder, EndFolder, Link, EndLink
};
extern Tag vein_bookmark_tag(const void *, size_t, uint64_t *, size_t);

enum { MaxBytes = 16 * 1024 * 1024, MaxItems = 50000, MaxField = 65536,
       MaxFolders = 4096 };

// Strict RFC 3629 UTF-8 validation (rejects overlong forms, UTF-16 surrogates,
// and values above U+10FFFF) without allocating a temporary UTF-16 NSString.
static BOOL ValidUTF8(const uint8_t *bytes, size_t length) {
    size_t i = 0;
    while (i < length) {
        if (bytes[i] < 0x80) {
            while (i + 8 <= length) {
                uint64_t chunk;
                memcpy(&chunk, bytes + i, sizeof(chunk));
                if (chunk & 0x8080808080808080ULL) break;
                i += 8;
            }
            while (i < length && bytes[i] < 0x80) i++;
            continue;
        }
        uint8_t b0 = bytes[i];
        if (b0 >= 0xC2 && b0 <= 0xDF) {
            if (i + 1 >= length || (bytes[i + 1] & 0xC0) != 0x80) return NO;
            i += 2;
        } else if (b0 == 0xE0) {
            if (i + 2 >= length || bytes[i + 1] < 0xA0 || bytes[i + 1] > 0xBF ||
                (bytes[i + 2] & 0xC0) != 0x80) return NO;
            i += 3;
        } else if ((b0 >= 0xE1 && b0 <= 0xEC) || (b0 >= 0xEE && b0 <= 0xEF)) {
            if (i + 2 >= length || (bytes[i + 1] & 0xC0) != 0x80 ||
                (bytes[i + 2] & 0xC0) != 0x80) return NO;
            i += 3;
        } else if (b0 == 0xED) {
            if (i + 2 >= length || bytes[i + 1] < 0x80 || bytes[i + 1] > 0x9F ||
                (bytes[i + 2] & 0xC0) != 0x80) return NO;
            i += 3;
        } else if (b0 == 0xF0) {
            if (i + 3 >= length || bytes[i + 1] < 0x90 || bytes[i + 1] > 0xBF ||
                (bytes[i + 2] & 0xC0) != 0x80 || (bytes[i + 3] & 0xC0) != 0x80) return NO;
            i += 4;
        } else if (b0 >= 0xF1 && b0 <= 0xF3) {
            if (i + 3 >= length || (bytes[i + 1] & 0xC0) != 0x80 ||
                (bytes[i + 2] & 0xC0) != 0x80 || (bytes[i + 3] & 0xC0) != 0x80) return NO;
            i += 4;
        } else if (b0 == 0xF4) {
            if (i + 3 >= length || bytes[i + 1] < 0x80 || bytes[i + 1] > 0x8F ||
                (bytes[i + 2] & 0xC0) != 0x80 || (bytes[i + 3] & 0xC0) != 0x80) return NO;
            i += 4;
        } else {
            return NO;
        }
    }
    return YES;
}

// Read only a regular file. Bound the read even if it grows after fstat.
static NSData *ReadHTML(NSURL *url, BOOL *unreadable) {
    *unreadable = YES;
    if (!url.isFileURL) return nil;
    int fd = open(url.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat st;
    *unreadable = fstat(fd, &st) || !S_ISREG(st.st_mode);
    BOOL ok = !*unreadable && st.st_size > 0 && st.st_size <= MaxBytes;
    NSMutableData *data = ok ? [NSMutableData dataWithCapacity:(NSUInteger)st.st_size] : nil;
    uint8_t buffer[32768];
    while (ok) {
        ssize_t n = read(fd, buffer, sizeof buffer);
        if (!n) break;
        if (n < 0) {
            *unreadable = YES;
            break;
        }
        if (data.length + n > MaxBytes || memchr(buffer, 0, n)) ok = NO;
        else [data appendBytes:buffer length:n];
    }
    close(fd);
    return !*unreadable && ok && data.length == (NSUInteger)st.st_size &&
        ValidUTF8(data.bytes, data.length) ? data : nil;
}

// Decode once. Unknown references stay literal. Never feed text back into
// the tag scanner, an HTML view, or a parser that can resolve a DTD.
static NSString *Field(const uint8_t *bytes, NSUInteger length) {
    // Bound even the temporary encoded form. The longest supported
    // reference (&#x00000041;) uses 12 bytes for one decoded byte.
    if (length > 12 * MaxField) return nil;
    if (!length) return @"";
    const uint8_t *amp = memchr(bytes, '&', length);
    if (!amp) {
        return length <= MaxField
            ? [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding]
            : nil;
    }

    uint8_t stack[4096];
    size_t cap = length < MaxField ? length : MaxField;
    uint8_t *out = cap <= sizeof(stack) ? stack : malloc(cap);
    if (!out) return nil;
    size_t outLen = 0;

    const uint8_t *p = bytes;
    const uint8_t *end = bytes + length;
    while (p < end) {
        if (!amp) {
            size_t rem = (size_t)(end - p);
            if (outLen + rem > MaxField) { if (out != stack) free(out); return nil; }
            memcpy(out + outLen, p, rem);
            outLen += rem;
            break;
        }
        if (amp > p) {
            size_t run = (size_t)(amp - p);
            if (outLen + run > MaxField) { if (out != stack) free(out); return nil; }
            memcpy(out + outLen, p, run);
            outLen += run;
            p = amp;
        }

        // Match &(amp|AMP|lt|LT|gt|GT|quot|QUOT|apos|nbsp|#[0-9]{1,8}|#[xX][0-9a-fA-F]{1,8});
        size_t avail = (size_t)(end - p);
        size_t consumed = 0;
        uint8_t repl[4];
        size_t replLen = 0;

        if (avail >= 4 && p[1] == '#') {
            size_t q = 2;
            BOOL hex = (p[2] == 'x' || p[2] == 'X');
            if (hex) q = 3;
            size_t dstart = q;
            uint64_t val = 0;
            while (q < avail && q - dstart < 8) {
                uint8_t ch = p[q];
                uint8_t d;
                if (ch >= '0' && ch <= '9') d = ch - '0';
                else if (hex && ch >= 'a' && ch <= 'f') d = 10 + (ch - 'a');
                else if (hex && ch >= 'A' && ch <= 'F') d = 10 + (ch - 'A');
                else break;
                val = hex ? ((val << 4) | d) : (val * 10 + d);
                q++;
            }
            if (q > dstart && q < avail && p[q] == ';') {
                if (val == 0 || val > 0x10ffff || (val >= 0xd800 && val <= 0xdfff)) {
                    if (out != stack) free(out);
                    return nil;
                }
                if (val <= 0x7f) {
                    repl[0] = (uint8_t)val;
                    replLen = 1;
                } else if (val <= 0x7ff) {
                    repl[0] = (uint8_t)(0xC0 | (val >> 6));
                    repl[1] = (uint8_t)(0x80 | (val & 0x3F));
                    replLen = 2;
                } else if (val <= 0xffff) {
                    repl[0] = (uint8_t)(0xE0 | (val >> 12));
                    repl[1] = (uint8_t)(0x80 | ((val >> 6) & 0x3F));
                    repl[2] = (uint8_t)(0x80 | (val & 0x3F));
                    replLen = 3;
                } else {
                    repl[0] = (uint8_t)(0xF0 | (val >> 18));
                    repl[1] = (uint8_t)(0x80 | ((val >> 12) & 0x3F));
                    repl[2] = (uint8_t)(0x80 | ((val >> 6) & 0x3F));
                    repl[3] = (uint8_t)(0x80 | (val & 0x3F));
                    replLen = 4;
                }
                consumed = q + 1;
            }
        } else if (avail >= 4 && p[3] == ';') {
            if ((p[1] == 'l' && p[2] == 't') || (p[1] == 'L' && p[2] == 'T')) {
                repl[0] = '<'; replLen = 1; consumed = 4;
            } else if ((p[1] == 'g' && p[2] == 't') || (p[1] == 'G' && p[2] == 'T')) {
                repl[0] = '>'; replLen = 1; consumed = 4;
            }
        } else if (avail >= 5 && p[4] == ';') {
            if ((p[1] == 'a' && p[2] == 'm' && p[3] == 'p') ||
                (p[1] == 'A' && p[2] == 'M' && p[3] == 'P')) {
                repl[0] = '&'; replLen = 1; consumed = 5;
            }
        } else if (avail >= 6 && p[5] == ';') {
            if (memcmp(p + 1, "quot", 4) == 0 || memcmp(p + 1, "QUOT", 4) == 0) {
                repl[0] = '"'; replLen = 1; consumed = 6;
            } else if (memcmp(p + 1, "apos", 4) == 0) {
                repl[0] = '\''; replLen = 1; consumed = 6;
            } else if (memcmp(p + 1, "nbsp", 4) == 0) {
                repl[0] = 0xC2; repl[1] = 0xA0; replLen = 2; consumed = 6;
            }
        }

        if (consumed) {
            if (outLen + replLen > MaxField) { if (out != stack) free(out); return nil; }
            memcpy(out + outLen, repl, replLen);
            outLen += replLen;
            p += consumed;
        } else {
            if (outLen + 1 > MaxField) { if (out != stack) free(out); return nil; }
            out[outLen++] = '&';
            p++;
        }
        amp = (p < end) ? memchr(p, '&', (size_t)(end - p)) : NULL;
    }

    NSString *result = [[NSString alloc] initWithBytes:out length:outLen encoding:NSUTF8StringEncoding];
    if (out != stack) free(out);
    return result;
}

// Folder names need not be unique. Match the nth occurrence under the
// same parent, preserving empty and identically named sibling folders.
@interface ImportFolder : NSObject
@property NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *folders;
@property NSCountedSet<NSString *> *seen;
@property NSMutableSet<NSString *> *urls;
@end
@implementation ImportFolder
- (instancetype)init {
    if ((self = [super init])) {
        _folders = [NSMutableDictionary dictionary];
        _seen = [NSCountedSet set];
        _urls = [NSMutableSet set];
    }
    return self;
}
@end

@interface BookmarkImport : NSObject
@property NSMutableArray<VeinBookmark> *rows;
@property NSUInteger duplicates, skipped;
@end

@implementation BookmarkImport
- (instancetype)initWithData:(NSData *)data existing:(NSArray<VeinBookmark> *)existing {
    if (!(self = [super init]) || !data.length || !existing) return nil;
    _rows = existing.mutableCopy;
    NSMutableDictionary<NSString *, ImportFolder *> *index = [NSMutableDictionary dictionary];
    index[@""] = [ImportFolder new];
    for (VeinBookmark row in existing) {
        if (!row[@"url"]) index[row[@"id"]] = [ImportFolder new];
    }
    for (VeinBookmark row in existing) {
        ImportFolder *parent = index[row[@"parent"]];
        if (row[@"url"]) {
            [parent.urls addObject:VeinBookmarkDestinationString(row[@"url"]) ?: row[@"url"]];
        } else {
            NSString *name = row[@"title"];
            if (!parent.folders[name]) parent.folders[name] = [NSMutableArray array];
            [parent.folders[name] addObject:row[@"id"]];
        }
    }

    // Safari can omit the outer DL. Every nested DL must belong to
    // exactly one H3. Reject broken structure instead of flattening it.
    NSMutableArray<NSString *> *path = [NSMutableArray arrayWithObject:@""];
    BOOL outer = NO, closed = NO, item = NO;
    NSUInteger entries = 0, folders = 0;
    NSString *pending = nil, *href = nil;
    Tag title = Invalid;
    const uint8_t *cursor = data.bytes, *end = cursor + data.length;
    while (cursor < end) @autoreleasepool {
        for (NSUInteger batch = 0; batch < 256 && cursor < end; batch++) {
            const uint8_t *start = memchr(cursor, '<', end - cursor);
            if (!start) { cursor = end; break; }
            uint64_t span[3];
            Tag tag = vein_bookmark_tag(start, end - start, span, 3);
            if (tag == Invalid) return nil;
            const uint8_t *text = cursor;
            cursor = start + span[0];
            if (tag == Ignore && !title) continue;
            if (closed || (pending && tag != List)) return nil;
            if (title) {
                if (tag != (title == Link ? EndLink : EndFolder)) return nil;
                NSString *name = Field(text, start - text);
                if (!name) return nil;
                NSString *parent = path.lastObject;
                ImportFolder *scope = index[parent];
                if (title == Link) {
                    NSString *url = VeinBookmarkDestinationString(href);
                    if (!url) _skipped++;
                    else if ([scope.urls containsObject:url]) _duplicates++;
                    else {
                        [scope.urls addObject:url];
                        [_rows addObject:@{@"id": NSUUID.UUID.UUIDString, @"parent": parent, @"url": url,
                                           @"title": name.length ? name : url}];
                    }
                } else {
                    if (path.count > VeinBookmarkMaxDepth || ++folders > MaxFolders) return nil;
                    if (![name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
                        name = @"Untitled Folder";
                    NSUInteger ordinal = [scope.seen countForObject:name];
                    [scope.seen addObject:name];
                    if (ordinal < scope.folders[name].count) {
                        pending = scope.folders[name][ordinal];
                        _duplicates++;
                    } else {
                        pending = NSUUID.UUID.UUIDString;
                        index[pending] = [ImportFolder new];
                        [_rows addObject:@{@"id": pending, @"parent": parent, @"title": name}];
                    }
                }
                title = Invalid;
            } else if (tag == List) {
                if (pending) [path addObject:pending];
                else if (!entries && !outer) outer = YES;
                else return nil;
                pending = nil;
            } else if (tag == EndList) {
                if (path.count > 1) [path removeLastObject];
                else if (outer) closed = YES;
                else return nil;
                item = NO;
            } else if (tag == Item) {
                item = YES;
            } else if (item && (tag == Folder || tag == Link)) {
                if (++entries > MaxItems) return nil;
                item = NO;
                title = tag;
                if (tag == Link) href = Field(start + span[1], span[2]);
            } else return nil;
        }
    }
    if (path.count != 1 || pending || title || outer != closed || (!outer && !entries)) return nil;
    return self;
}
@end

typedef struct {
    uint8_t *bytes;
    size_t length;
    size_t capacity;
    BOOL failed;
} HTMLBuffer;

static BOOL HTMLReserve(HTMLBuffer *b, size_t extra) {
    if (b->failed) return NO;
    if (extra <= b->capacity - b->length) return YES;
    size_t needed = b->length + extra;
    if (needed < b->length) { b->failed = YES; return NO; }
    size_t cap = b->capacity ? b->capacity : 4096;
    while (cap < needed) {
        if (cap > SIZE_MAX / 2) { cap = needed; break; }
        cap *= 2;
    }
    uint8_t *grown = realloc(b->bytes, cap);
    if (!grown) { b->failed = YES; return NO; }
    b->bytes = grown;
    b->capacity = cap;
    return YES;
}

static inline void HTMLAppendBytes(HTMLBuffer *b, const void *src, size_t n) {
    if (!n || !HTMLReserve(b, n)) return;
    memcpy(b->bytes + b->length, src, n);
    b->length += n;
}

#define HTMLAppendLit(b, lit) HTMLAppendBytes((b), (lit), sizeof(lit) - 1)

static void HTMLAppendEscapedASCII(HTMLBuffer *b, const uint8_t *s, size_t len) {
    // Worst case: 6 bytes per input byte ("&quot;").
    if (!HTMLReserve(b, len)) return;
    size_t runStart = 0;
    for (size_t i = 0; i < len; i++) {
        uint8_t c = s[i];
        const char *rep = NULL;
        size_t repLen = 0;
        switch (c) {
            case 0:    rep = "\xEF\xBF\xBD"; repLen = 3; break;
            case '&':  rep = "&amp;";  repLen = 5; break;
            case '<':  rep = "&lt;";   repLen = 4; break;
            case '>':  rep = "&gt;";   repLen = 4; break;
            case '"':  rep = "&quot;"; repLen = 6; break;
            case '\'': rep = "&#39;";  repLen = 5; break;
            default: continue;
        }
        if (i > runStart) HTMLAppendBytes(b, s + runStart, i - runStart);
        HTMLAppendBytes(b, rep, repLen);
        runStart = i + 1;
    }
    if (len > runStart) HTMLAppendBytes(b, s + runStart, len - runStart);
}

// Single-pass UTF-16 -> escaped UTF-8. Repairs isolated surrogates and
// HTML-invalid NULs to U+FFFD without mutating the source NSString.
static void HTMLAppendEscapedUTF16(HTMLBuffer *b, const UniChar *u, size_t len) {
    // Reserve up to 6 bytes per UTF-16 code unit in chunks or grow on demand.
    if (!HTMLReserve(b, len)) return;
    for (size_t i = 0; i < len; i++) {
        UniChar c = u[i];
        if (c < 0x80) {
            switch (c) {
                case 0:    HTMLAppendLit(b, "\xEF\xBF\xBD"); break;
                case '&':  HTMLAppendLit(b, "&amp;"); break;
                case '<':  HTMLAppendLit(b, "&lt;"); break;
                case '>':  HTMLAppendLit(b, "&gt;"); break;
                case '"':  HTMLAppendLit(b, "&quot;"); break;
                case '\'': HTMLAppendLit(b, "&#39;"); break;
                default:
                    if (!HTMLReserve(b, 1)) return;
                    b->bytes[b->length++] = (uint8_t)c;
                    break;
            }
        } else if (c < 0x800) {
            if (!HTMLReserve(b, 2)) return;
            b->bytes[b->length++] = (uint8_t)(0xC0 | (c >> 6));
            b->bytes[b->length++] = (uint8_t)(0x80 | (c & 0x3F));
        } else if (CFStringIsSurrogateHighCharacter(c)) {
            if (i + 1 < len && CFStringIsSurrogateLowCharacter(u[i + 1])) {
                uint32_t cp = 0x10000 + (((uint32_t)(c - 0xD800) << 10) | (uint32_t)(u[++i] - 0xDC00));
                if (!HTMLReserve(b, 4)) return;
                b->bytes[b->length++] = (uint8_t)(0xF0 | (cp >> 18));
                b->bytes[b->length++] = (uint8_t)(0x80 | ((cp >> 12) & 0x3F));
                b->bytes[b->length++] = (uint8_t)(0x80 | ((cp >> 6) & 0x3F));
                b->bytes[b->length++] = (uint8_t)(0x80 | (cp & 0x3F));
            } else {
                HTMLAppendLit(b, "\xEF\xBF\xBD");
            }
        } else if (CFStringIsSurrogateLowCharacter(c)) {
            HTMLAppendLit(b, "\xEF\xBF\xBD");
        } else {
            if (!HTMLReserve(b, 3)) return;
            b->bytes[b->length++] = (uint8_t)(0xE0 | (c >> 12));
            b->bytes[b->length++] = (uint8_t)(0x80 | ((c >> 6) & 0x3F));
            b->bytes[b->length++] = (uint8_t)(0x80 | (c & 0x3F));
        }
    }
}

static void HTMLAppendEscaped(HTMLBuffer *b, NSString *text) {
    NSUInteger len = text.length;
    if (!len) return;
    CFStringRef cf = (__bridge CFStringRef)text;
    const char *ascii = CFStringGetCStringPtr(cf, kCFStringEncodingASCII);
    if (ascii) {
        HTMLAppendEscapedASCII(b, (const uint8_t *)ascii, len);
        return;
    }
    const UniChar *utf16 = CFStringGetCharactersPtr(cf);
    if (utf16) {
        HTMLAppendEscapedUTF16(b, utf16, len);
        return;
    }
    UniChar chunk[512];
    NSUInteger pos = 0;
    while (pos < len && !b->failed) {
        NSUInteger n = len - pos;
        if (n > 512) n = 512;
        CFStringGetCharacters(cf, CFRangeMake((CFIndex)pos, (CFIndex)n), chunk);
        // Keep a surrogate pair intact across chunk boundaries.
        if (n > 1 && pos + n < len && CFStringIsSurrogateHighCharacter(chunk[n - 1])) n--;
        HTMLAppendEscapedUTF16(b, chunk, n);
        pos += n;
    }
}

typedef NSDictionary<NSString *, NSArray<VeinBookmark> *> *Children;

// VeinReadBookmarks has already checked for cycles and bounded the depth.
// Serialize only the three portable fields. Keep every sibling in order.
static NSUInteger AppendList(HTMLBuffer *html, Children children, NSString *parent) {
    NSUInteger unsupported = 0;
    HTMLAppendLit(html, "<DL><p>\n");
    for (VeinBookmark row in children[parent]) {
        NSString *rawURL = row[@"url"];
        if (rawURL) {
            NSString *url = VeinBookmarkDestinationString(rawURL);
            if (!url) {
                unsupported++;
                continue;
            }
            HTMLAppendLit(html, "<DT><A HREF=\"");
            HTMLAppendEscaped(html, url);
            HTMLAppendLit(html, "\">");
            HTMLAppendEscaped(html, row[@"title"]);
            HTMLAppendLit(html, "</A>\n");
        } else {
            HTMLAppendLit(html, "<DT><H3>");
            HTMLAppendEscaped(html, row[@"title"]);
            HTMLAppendLit(html, "</H3>\n");
            unsupported += AppendList(html, children, row[@"id"]);
        }
    }
    HTMLAppendLit(html, "</DL><p>\n");
    return unsupported;
}

@interface VeinBookmarkHTML : NSObject <VeinFeature, NSMenuItemValidation>
@end

@implementation VeinBookmarkHTML {
    __weak VeinBrowser *_browser;
    dispatch_block_t _restore;
}
VEIN_FEATURE(VeinBookmarkHTML)

+ (NSData *)HTMLForRows:(NSArray<VeinBookmark> *)rows failure:(NSString **)failure {
    if (!rows) {
        *failure = @"Couldn’t read your bookmarks. Check the collection and try again.";
        return nil;
    }
    NSMutableDictionary<NSString *, NSMutableArray<VeinBookmark> *> *children = [NSMutableDictionary dictionary];
    for (VeinBookmark row in rows) {
        NSString *parent = row[@"parent"];
        NSMutableArray<VeinBookmark> *siblings = children[parent];
        if (!siblings) {
            siblings = [NSMutableArray array];
            children[parent] = siblings;
        }
        [siblings addObject:row];
    }
    size_t initialCap = rows.count <= (SIZE_MAX - 256) / 128 ? rows.count * 128 + 256 : 4096;
    HTMLBuffer html = { .bytes = malloc(initialCap), .length = 0, .capacity = initialCap, .failed = NO };
    if (!html.bytes) {
        html.capacity = 0;
        html.failed = YES;
    }
    HTMLAppendLit(&html, "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n"
        "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n"
        "<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n");
    // A legacy row can be readable but unsafe to put in a clickable file.
    // Refuse the entire export instead of silently producing a partial copy.
    NSUInteger unsupported = AppendList(&html, children, @"");
    if (unsupported) {
        free(html.bytes);
        *failure = [NSString stringWithFormat:
            @"Unsupported addresses: %lu. In Show Bookmarks, edit or remove addresses that aren’t "
             "HTTP or HTTPS or that include a username or password.", (unsigned long)unsupported];
        return nil;
    }
    if (html.failed) {
        free(html.bytes);
        *failure = @"Check your bookmark titles for invalid text and try again.";
        return nil;
    }
    return [NSData dataWithBytesNoCopy:html.bytes length:html.length freeWhenDone:YES];
}

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        NSMenu *menu = VeinMenu(browser, @"Bookmarks");
        if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
        VeinAddMenuItem(menu, @"Import Bookmarks…", @"", 0, self, @selector(importBookmarks:));
        VeinAddMenuItem(menu, @"Export Bookmarks…", @"", 0, self, @selector(exportBookmarks:));
    }
    return self;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    NSWindow *window = _browser.window;
    return window && !_restore && !window.attachedSheet && !window.miniaturized &&
        (!NSApp.keyWindow || NSApp.keyWindow == window);
}

- (void)windowWillClose {
    _browser = nil;
    _restore = nil;
}

- (void)finish {
    if (_restore) _restore();
    _restore = nil;
}

- (void)fail:(NSString *)heading message:(NSString *)message {
    if (!_browser) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = heading;
    alert.informativeText = message;
    [alert beginSheetModalForWindow:_browser.window completionHandler:^(NSModalResponse result) {
        [self finish];
    }];
}

- (void)exportBookmarks:(id)sender {
    if (!_browser || _restore || _browser.window.attachedSheet) return;
    _restore = VeinCaptureFocus(_browser);
    NSSavePanel *panel = NSSavePanel.savePanel;
    panel.message = @"Export all bookmarks and folders. Saved URLs may contain personal information.";
    panel.allowedContentTypes = @[UTTypeHTML];
    panel.nameFieldStringValue = @"Bookmarks.html";
    panel.extensionHidden = NO;
    [panel beginSheetModalForWindow:_browser.window completionHandler:^(NSModalResponse result) {
        // Only the system panel can authorize replacement. An interrupted
        // atomic write leaves the previous copy at the selected path.
        if (self->_browser && result == NSModalResponseOK) {
            NSString *failure = nil;
            NSData *data = [VeinBookmarkHTML HTMLForRows:VeinReadBookmarks() failure:&failure];
            if (!data || !panel.URL.isFileURL || ![data writeToURL:panel.URL options:NSDataWritingAtomic error:NULL]) {
                [self fail:@"Couldn’t export bookmarks" message:failure ?:
                    @"Check disk space and permissions, or choose a different destination."];
                return;
            }
        }
        [self finish];
    }];
}

- (void)importBookmarks:(id)sender {
    if (!_browser || _restore || _browser.window.attachedSheet) return;
    _restore = VeinCaptureFocus(_browser);
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.message = @"Choose a bookmark HTML file to preview. Vein reads it locally.";
    [panel beginSheetModalForWindow:_browser.window completionHandler:^(NSModalResponse result) {
        if (!self->_browser || result != NSModalResponseOK) {
            [self finish];
            return;
        }
        NSURL *url = panel.URL;
        NSArray *before = VeinReadBookmarks();
        if (!before) {
            [self fail:@"Couldn’t import bookmarks" message:@"Check your bookmark collection and try again."];
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL unreadable;
            NSData *data = ReadHTML(url, &unreadable);
            BookmarkImport *plan = [[BookmarkImport alloc] initWithData:data existing:before];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (unreadable) {
                    [self fail:@"Couldn’t read the bookmark file"
                       message:@"Check that the file still exists and you have permission to read it. Then choose it again."];
                } else {
                    [self preview:plan existing:before];
                }
            });
        });
    }];
}

- (void)preview:(BookmarkImport *)plan existing:(NSArray *)before {
    if (!_browser) return;
    if (!plan) {
        [self fail:@"Couldn’t import bookmarks"
           message:@"Choose a complete UTF-8 bookmark HTML export up to 16 MiB, with at most "
                   "50,000 entries, 4,096 folders, 32 levels and 64 KiB per title. Try a smaller export."];
        return;
    }
    NSUInteger added = plan.rows.count - before.count;
    NSAlert *alert = [NSAlert new];
    alert.messageText = added ? @"Add bookmarks and folders?" : @"No new bookmarks or folders";
    alert.informativeText = [NSString stringWithFormat:
        @"Destination: Top level of Bookmarks\n%lu accepted, %lu duplicates, %lu skipped\n\n"
         "Duplicates match a folder name or an address in the same folder. Existing titles stay. "
         "Vein skips missing or invalid addresses, those over 64 KiB and those outside HTTP or HTTPS "
         "or containing a username or password.",
        (unsigned long)added, (unsigned long)plan.duplicates, (unsigned long)plan.skipped];
    if (added) {
        [alert addButtonWithTitle:@"Import"];
        [alert addButtonWithTitle:@"Cancel"];
    }
    [alert beginSheetModalForWindow:_browser.window completionHandler:^(NSModalResponse result) {
        NSError *error = nil;
        if (self->_browser && added && result == NSAlertFirstButtonReturn &&
            !VeinWriteBookmarks(before, plan.rows, &error)) {
            [self fail:@"Couldn’t import bookmarks" message:error.localizedDescription];
        } else {
            [self finish];
        }
    }];
}
@end
