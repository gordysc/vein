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

// Read only a regular file. Bound the read even if it grows after fstat.
static NSData *ReadHTML(NSURL *url, BOOL *unreadable) {
    *unreadable = YES;
    if (!url.isFileURL) return nil;
    int fd = open(url.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat st;
    *unreadable = fstat(fd, &st) || !S_ISREG(st.st_mode);
    BOOL ok = !*unreadable && st.st_size > 0 && st.st_size <= MaxBytes;
    NSMutableData *data = [NSMutableData data];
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
    return !*unreadable && ok && data.length == st.st_size && [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        ? data : nil;
}

// Decode once. Unknown references stay literal. Never feed text back into
// the tag scanner, an HTML view, or a parser that can resolve a DTD.
static NSString *Field(const uint8_t *bytes, NSUInteger length) {
    // Bound even the temporary encoded form. The longest supported
    // reference (&#x00000041;) uses 12 bytes for one decoded byte.
    if (length > 12 * MaxField) return nil;
    NSString *text = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
    if (![text containsString:@"&"]) return length <= MaxField ? text : nil;
    static NSRegularExpression *references;
    static NSDictionary *named;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        references = [NSRegularExpression regularExpressionWithPattern:
            @"&(amp|AMP|lt|LT|gt|GT|quot|QUOT|apos|nbsp|#[0-9]{1,8}|#[xX][0-9a-fA-F]{1,8});"
            options:0 error:NULL];
        named = @{@"amp": @"&", @"lt": @"<", @"gt": @">", @"quot": @"\"", @"apos": @"'", @"nbsp": @"\u00a0"};
    });
    NSMutableString *result = [NSMutableString string];
    NSUInteger start = 0;
    for (NSTextCheckingResult *match in [references matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        [result appendString:[text substringWithRange:NSMakeRange(start, match.range.location - start)]];
        NSString *name = [text substringWithRange:[match rangeAtIndex:1]].lowercaseString;
        if ([name hasPrefix:@"#"]) {
            BOOL hex = [name hasPrefix:@"#x"];
            UTF32Char c = (UTF32Char)strtoul(name.UTF8String + (hex ? 2 : 1), NULL, hex ? 16 : 10);
            if (!c || c > 0x10ffff || (c >= 0xd800 && c <= 0xdfff)) return nil;
            [result appendString:[[NSString alloc] initWithBytes:&c length:sizeof c encoding:NSUTF32LittleEndianStringEncoding]];
        } else {
            [result appendString:named[name]];
        }
        start = NSMaxRange(match.range);
    }
    [result appendString:[text substringFromIndex:start]];
    return [result lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= MaxField ? result : nil;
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
            [parent.urls addObject:VeinBookmarkDestination(row[@"url"]).absoluteString ?: row[@"url"]];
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
        const uint8_t *start = memchr(cursor, '<', end - cursor);
        if (!start) break;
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
            NSString *identifier = NSUUID.UUID.UUIDString;
            if (title == Link) {
                NSString *url = VeinBookmarkDestination(href).absoluteString;
                if (!url) _skipped++;
                else if ([scope.urls containsObject:url]) _duplicates++;
                else {
                    [scope.urls addObject:url];
                    [_rows addObject:@{@"id": identifier, @"parent": parent, @"url": url,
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
                    pending = identifier;
                    index[pending] = [ImportFolder new];
                    [_rows addObject:@{@"id": identifier, @"parent": parent, @"title": name}];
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
    if (path.count != 1 || pending || title || outer != closed || (!outer && !entries)) return nil;
    return self;
}
@end

// A page may have sliced a title through an emoji. Foundation can fail
// UTF-8 conversion even with lossy conversion enabled. Repair only the
// isolated halves and HTML-invalid NULs in the exported copy.
static NSString *PortableTitle(NSString *text) {
    NSMutableString *repaired = nil;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (CFStringIsSurrogateHighCharacter(c)) {
            if (i + 1 < text.length && CFStringIsSurrogateLowCharacter([text characterAtIndex:i + 1])) {
                i++;
                continue;
            }
        } else if (c != 0 && !CFStringIsSurrogateLowCharacter(c)) continue;
        if (!repaired) repaired = text.mutableCopy;
        [repaired replaceCharactersInRange:NSMakeRange(i, 1) withString:@"\uFFFD"];
    }
    return repaired ?: text;
}

static NSString *Escape(NSString *text) {
    text = [text stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    text = [text stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    text = [text stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    text = [text stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
    return [text stringByReplacingOccurrencesOfString:@"'" withString:@"&#39;"];
}

typedef NSDictionary<NSString *, NSArray<VeinBookmark> *> *Children;

// VeinReadBookmarks has already checked for cycles and bounded the depth.
// Serialize only the three portable fields. Keep every sibling in order.
static NSUInteger AppendList(NSMutableString *html, Children children, NSString *parent) {
    NSUInteger unsupported = 0;
    [html appendString:@"<DL><p>\n"];
    for (VeinBookmark row in children[parent]) @autoreleasepool {
        NSString *title = Escape(PortableTitle(row[@"title"]));
        if (row[@"url"]) {
            NSString *url = VeinBookmarkDestination(row[@"url"]).absoluteString;
            if (!url) {
                unsupported++;
                continue;
            }
            [html appendFormat:@"<DT><A HREF=\"%@\">%@</A>\n", Escape(url), title];
        } else {
            [html appendFormat:@"<DT><H3>%@</H3>\n", title];
            unsupported += AppendList(html, children, row[@"id"]);
        }
    }
    [html appendString:@"</DL><p>\n"];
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
        if (!children[parent]) children[parent] = [NSMutableArray array];
        [children[parent] addObject:row];
    }
    NSMutableString *html = [@"<!DOCTYPE NETSCAPE-Bookmark-file-1>\n"
        "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n"
        "<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n" mutableCopy];
    // A legacy row can be readable but unsafe to put in a clickable file.
    // Refuse the entire export instead of silently producing a partial copy.
    NSUInteger unsupported = AppendList(html, children, @"");
    if (unsupported) {
        *failure = [NSString stringWithFormat:
            @"Unsupported addresses: %lu. In Show Bookmarks, edit or remove addresses that aren’t "
             "HTTP or HTTPS or that include a username or password.", (unsigned long)unsupported];
        return nil;
    }
    NSData *data = [html dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) *failure = @"Check your bookmark titles for invalid text and try again.";
    return data;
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
