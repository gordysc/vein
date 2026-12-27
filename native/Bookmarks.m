#import "Bookmarks.h"
#import "Editing.h"
#import "Menus.h"
#import "Navigation.h"
#import "Tabs.h"
#import "BookmarkCollection.h"

extern bool vein_bookmark_matches(const char *, size_t, const char *, size_t, const char *, size_t);
extern uint64_t vein_bookmark_search_batch(const uint8_t *, size_t,
                                           const uint32_t *, size_t,
                                           const uint32_t *, size_t,
                                           const uint8_t *, size_t,
                                           uint32_t *, size_t);
extern int64_t vein_bookmark_write_index(int64_t, bool, int64_t, int64_t);

NSNotificationName const VeinBookmarksDidReloadNotification = @"VeinBookmarksDidReload";
static NSNotificationName const Changed = @"VeinBookmarksChanged";
typedef VeinBookmark Bookmark;

#define UTF8(s) ((s).UTF8String ?: ""), ((s).UTF8String ? [(s) lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : 0)

static NSString *Fold(NSString *text) {
    return [text.precomposedStringWithCanonicalMapping
        stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                            locale:NSLocale.currentLocale];
}

static BOOL Matches(Bookmark row, NSString *query) {
    NSString *title = Fold(row[@"title"]);
    NSString *url = Fold(row[@"url"] ?: @"");
    return vein_bookmark_matches(UTF8(title), UTF8(url), UTF8(query));
}

// Fast-path pure ASCII strings when the current locale uses standard ASCII
// case folding (bypassing ICU for ~95% of URLs and English titles while
// matching Fold() bit-for-bit, including Turkish/Azerbaijani locales).
static void AppendFoldedUTF8(NSMutableData *corpus, NSString *text, BOOL asciiSimpleFold) {
    NSUInteger len = text.length;
    if (!len) return;
    const char *ascii = CFStringGetCStringPtr((__bridge CFStringRef)text, kCFStringEncodingASCII);
    if (ascii) {
        BOOL pure = YES;
        for (NSUInteger i = 0; i < len; i++) {
            unsigned char c = (unsigned char)ascii[i];
            if (c == 0 || c >= 0x80 || (!asciiSimpleFold && c >= 'A' && c <= 'Z')) {
                pure = NO;
                break;
            }
        }
        if (pure) {
            NSUInteger base = corpus.length;
            corpus.length = base + len;
            uint8_t *dst = (uint8_t *)corpus.mutableBytes + base;
            for (NSUInteger i = 0; i < len; i++) {
                unsigned char c = (unsigned char)ascii[i];
                dst[i] = (c >= 'A' && c <= 'Z') ? (uint8_t)(c + ('a' - 'A')) : (uint8_t)c;
            }
            return;
        }
    }
    NSString *folded = Fold(text);
    const char *utf8 = folded.UTF8String;
    if (!utf8) return;
    NSUInteger utf8Len = [folded lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (utf8Len) [corpus appendBytes:utf8 length:utf8Len];
}

@interface VeinBookmarkSearchIndex : NSObject
- (instancetype)initWithRows:(NSArray<Bookmark> *)rows;
- (void)enumerateMatchesForFoldedQuery:(NSString *)query
                                  rows:(NSArray<Bookmark> *)rows
                            usingBlock:(BOOL (^)(NSUInteger rowIndex))block;
- (NSArray<Bookmark> *)matchingRowsForFoldedQuery:(NSString *)query
                                             rows:(NSArray<Bookmark> *)rows;
@end

@implementation VeinBookmarkSearchIndex {
    NSMutableData *_corpus;
    NSMutableData *_recOffsets;
    NSMutableData *_titleEnds;
    NSUInteger _count;
    BOOL _valid;
}

- (instancetype)initWithRows:(NSArray<Bookmark> *)rows {
    if (!(self = [super init])) return nil;
    _count = rows.count;
    if (!_count || _count > UINT32_MAX) {
        _valid = (_count == 0);
        return self;
    }
    NSUInteger initialBytes = MIN(_count * 128, (NSUInteger)(16 * 1024 * 1024));
    _corpus = [NSMutableData dataWithCapacity:initialBytes];
    _recOffsets = [NSMutableData dataWithLength:(_count + 1) * sizeof(uint32_t)];
    _titleEnds = [NSMutableData dataWithLength:_count * sizeof(uint32_t)];
    uint32_t *offsets = _recOffsets.mutableBytes;
    uint32_t *titleEnds = _titleEnds.mutableBytes;
    BOOL asciiSimpleFold = [Fold(@"ABCDEFGHIJKLMNOPQRSTUVWXYZ") isEqualToString:@"abcdefghijklmnopqrstuvwxyz"];
    offsets[0] = 0;
    for (NSUInteger base = 0; base < _count; base += 1024) {
        @autoreleasepool {
            NSUInteger end = MIN(base + 1024, _count);
            for (NSUInteger i = base; i < end; i++) {
                Bookmark row = rows[i];
                AppendFoldedUTF8(_corpus, row[@"title"], asciiSimpleFold);
                if (_corpus.length > UINT32_MAX) {
                    _valid = NO;
                    return self;
                }
                titleEnds[i] = (uint32_t)_corpus.length;
                NSString *url = row[@"url"];
                if (url.length) AppendFoldedUTF8(_corpus, url, asciiSimpleFold);
                if (_corpus.length > UINT32_MAX) {
                    _valid = NO;
                    return self;
                }
                offsets[i + 1] = (uint32_t)_corpus.length;
            }
        }
    }
    _valid = YES;
    return self;
}

- (void)enumerateMatchesForFoldedQuery:(NSString *)query
                                  rows:(NSArray<Bookmark> *)rows
                            usingBlock:(BOOL (^)(NSUInteger rowIndex))block {
    if (!_count) return;
    if (!_valid) {
        for (NSUInteger i = 0; i < rows.count; i++) {
            if (Matches(rows[i], query) && !block(i)) break;
        }
        return;
    }
    const char *qPtr = query.UTF8String;
    const uint8_t *qBytes = qPtr ? (const uint8_t *)qPtr : (const uint8_t *)"";
    size_t qLen = qPtr ? [query lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : 0;
    const uint8_t *corpusBytes = _corpus.bytes ?: (const uint8_t *)"";
    size_t corpusLen = _corpus.length;
    const uint32_t *offsets = _recOffsets.bytes;
    const uint32_t *titleEnds = _titleEnds.bytes;
    uint32_t chunk[32];
    NSUInteger start = 0;
    while (start < _count) {
        size_t remaining = _count - start;
        uint64_t found = vein_bookmark_search_batch(
            corpusBytes, corpusLen,
            offsets + start, remaining + 1,
            titleEnds + start, remaining,
            qBytes, qLen,
            chunk, 32);
        for (uint64_t j = 0; j < found; j++) {
            if (!block(start + chunk[j])) return;
        }
        if (found < 32) break;
        start += (NSUInteger)chunk[found - 1] + 1;
    }
}

- (NSArray<Bookmark> *)matchingRowsForFoldedQuery:(NSString *)query
                                             rows:(NSArray<Bookmark> *)rows {
    NSMutableArray<Bookmark> *results = [NSMutableArray array];
    if (!_count) return results;
    if (!_valid) {
        for (Bookmark row in rows) {
            if (Matches(row, query)) [results addObject:row];
        }
        return results;
    }
    const char *qPtr = query.UTF8String;
    const uint8_t *qBytes = qPtr ? (const uint8_t *)qPtr : (const uint8_t *)"";
    size_t qLen = qPtr ? [query lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : 0;
    const uint8_t *corpusBytes = _corpus.bytes ?: (const uint8_t *)"";
    size_t corpusLen = _corpus.length;
    const uint32_t *offsets = _recOffsets.bytes;
    const uint32_t *titleEnds = _titleEnds.bytes;
    uint32_t chunk[1024];
    NSUInteger start = 0;
    while (start < _count) {
        size_t remaining = _count - start;
        uint64_t found = vein_bookmark_search_batch(
            corpusBytes, corpusLen,
            offsets + start, remaining + 1,
            titleEnds + start, remaining,
            qBytes, qLen,
            chunk, 1024);
        for (uint64_t j = 0; j < found; j++) {
            [results addObject:rows[start + chunk[j]]];
        }
        if (found < 1024) break;
        start += (NSUInteger)chunk[found - 1] + 1;
    }
    return results;
}
@end

// Bound repeated path text for large trees. Keep the original title for
// search and editing, and avoid cutting a UTF-16 surrogate pair in half.
static NSString *ShortLabel(NSString *text) {
    if (text.length <= 120) return text;
    NSUInteger end = CFStringIsSurrogateHighCharacter([text characterAtIndex:119]) ? 119 : 120;
    return [[text substringToIndex:end] stringByAppendingString:@"…"];
}

// Only validated trees reach this walk (at most 32 levels). Disambiguate
// display paths even for literal names like "Top Level" or "Trips (2)".
// A move or deletion always targets IDs, never these labels.
static void AddPaths(NSDictionary *children, NSString *parent, NSMutableDictionary *paths,
                     NSMutableDictionary *used) {
    NSString *prefix = parent.length ? [ShortLabel(paths[parent]) stringByAppendingString:@" › "] : @"";
    for (Bookmark folder in children[parent]) {
        NSString *key = folder[@"id"];
        NSString *base = [prefix stringByAppendingString:ShortLabel(folder[@"title"])];
        NSString *path = base;
        NSUInteger ordinal = [used[base] unsignedIntegerValue];
        while (used[path]) path = [NSString stringWithFormat:@"%@ (%lu)", base, (unsigned long)++ordinal];
        used[path] = @1;
        used[base] = @(MAX(ordinal, 1));
        paths[key] = path;
        AddPaths(children, key, paths, used);
    }
}

static NSDictionary *FolderPaths(NSArray<Bookmark> *rows) {
    NSMutableDictionary<NSString *, NSMutableArray *> *children = [NSMutableDictionary dictionary];
    for (Bookmark row in rows) {
        if (row[@"url"]) continue;
        NSString *parent = row[@"parent"];
        if (!children[parent]) children[parent] = [NSMutableArray array];
        [children[parent] addObject:row];
    }
    NSMutableDictionary *paths = [NSMutableDictionary dictionaryWithObject:@"Top Level" forKey:@""];
    AddPaths(children, @"", paths, [NSMutableDictionary dictionaryWithObject:@1 forKey:paths[@""]]);
    return paths;
}

static NSSet *Subtree(NSArray<Bookmark> *rows, Bookmark folder) {
    NSMutableSet<NSString *> *ids = [NSMutableSet set];
    if (!folder || folder[@"url"]) return ids;
    NSString *root = folder[@"id"];
    if (!root) return ids;
    // Parents can follow their children in storage. Build a single-pass
    // adjacency map and BFS from root, guarding against cycles via ids.
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *children = [NSMutableDictionary dictionary];
    for (Bookmark row in rows) {
        NSString *parent = row[@"parent"];
        NSString *rowID = row[@"id"];
        if (!parent || !rowID || (!parent.length && root.length)) continue;
        NSMutableArray<NSString *> *list = children[parent];
        if (!list) {
            list = [NSMutableArray array];
            children[parent] = list;
        }
        [list addObject:rowID];
    }
    [ids addObject:root];
    NSMutableArray<NSString *> *queue = [NSMutableArray arrayWithObject:root];
    for (NSUInteger head = 0; head < queue.count; head++) {
        NSString *current = queue[head];
        for (NSString *child in children[current]) {
            if (![ids containsObject:child]) {
                [ids addObject:child];
                if (children[child]) [queue addObject:child];
            }
        }
    }
    return ids;
}

static void FillFolders(NSPopUpButton *picker, NSArray<Bookmark> *rows, NSDictionary *paths,
                        NSString *selected, NSSet *excluded) {
    picker.autoenablesItems = NO;
    [picker removeAllItems];
    [picker addItemWithTitle:paths[@""]];
    picker.lastItem.representedObject = @"";
    for (Bookmark row in rows) {
        NSString *key = row[@"id"];
        if (row[@"url"] || [excluded containsObject:key]) continue;
        [picker addItemWithTitle:paths[key]];
        picker.lastItem.representedObject = key;
        if ([key isEqual:selected]) [picker selectItem:picker.lastItem];
    }
}

// Native pop-ups may be skipped by Tab when Keyboard Navigation is off.
@interface VeinBookmarkPanel : NSPanel
@property (weak) NSPopUpButton *folderPicker;
@end

@implementation VeinBookmarkPanel
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSPopUpButton *picker = self.folderPicker;
    NSEventModifierFlags modifiers = event.modifierFlags & (NSEventModifierFlagCommand |
        NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift);
    if (picker && modifiers == (NSEventModifierFlagCommand | NSEventModifierFlagOption) &&
        (event.keyCode == 125 || event.keyCode == 126)) {
        NSInteger next = picker.indexOfSelectedItem + (event.keyCode == 125 ? 1 : -1);
        if (next >= 0 && next < picker.numberOfItems) {
            [picker selectItemAtIndex:next];
            if (picker.action) [picker sendAction:picker.action to:picker.target];
        }
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end

@interface VeinBookmarks () <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@end

@implementation VeinBookmarks {
    __weak VeinBrowser *_browser;
    __weak VeinNavigation *_navigation;
    NSButton *_star;
    NSMenuItem *_bookmarkItem;
    NSArray<Bookmark> *_rows;
    VeinBookmarkSearchIndex *_searchIndex;
    NSMutableDictionary<NSString *, NSNumber *> *_urlIndex;
    NSMutableDictionary<NSString *, id> *_destinationCache;
    VeinBookmarkPanel *_sheet;
    NSString *_folder;
    NSDictionary *_paths;
    NSPopUpButton *_location, *_destination;
    NSArray<Bookmark> *_snapshot;
    NSSet *_removing;
    NSTextField *_message;
    NSTextField *_title;
    NSTextField *_url;
    Bookmark _original;
    Bookmark _selectionBeforeCreation;
    NSSearchField *_search;
    NSTableView *_table;
    NSArray<Bookmark> *_results;
    NSButton *_open, *_newTab, *_edit, *_remove;
    dispatch_block_t _openAfterDismissal;
}

VEIN_FEATURE(VeinBookmarks)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if (!(self = [super init])) return nil;
    _browser = browser;
    NSMenu *menu = VeinMenu(browser, @"Bookmarks");
    _bookmarkItem = VeinAddMenuItem(menu, @"Bookmark This Page…", @"d", NSEventModifierFlagCommand,
                                    self, @selector(bookmarkPage:));
    VeinAddMenuItem(menu, @"Show Bookmarks", @"b", NSEventModifierFlagCommand | NSEventModifierFlagOption,
                    self, @selector(showBookmarks:));
    _star = [NSButton buttonWithTitle:@"" target:self action:@selector(bookmarkPage:)];
    _star.imagePosition = NSImageOnly;
    _star.bezelStyle = NSBezelStyleToolbar;
    [browser.trailingControls addArrangedSubview:_star];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload:)
                                              name:Changed object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(localeChanged:)
                                              name:NSCurrentLocaleDidChangeNotification object:nil];
    [self reload:nil];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)invalidateCaches {
    _searchIndex = nil;
    _urlIndex = nil;
    _destinationCache = nil;
}

- (void)localeChanged:(NSNotification *)note {
    _searchIndex = nil;
}

- (VeinBookmarkSearchIndex *)searchIndex {
    if (!_searchIndex && _rows.count) {
        _searchIndex = [[VeinBookmarkSearchIndex alloc] initWithRows:_rows];
    }
    return _searchIndex;
}

- (NSInteger)indexForURL:(NSURL *)url {
    if (!url || !_rows.count) return -1;
    if (!_urlIndex) {
        NSMutableDictionary<NSString *, NSNumber *> *index =
            [NSMutableDictionary dictionaryWithCapacity:_rows.count];
        for (NSUInteger i = 0; i < _rows.count; i++) {
            NSString *entry = _rows[i][@"url"];
            if (entry && !index[entry]) index[entry] = @(i);
        }
        _urlIndex = index;
    }
    NSNumber *found = _urlIndex[url.absoluteString];
    return found ? found.integerValue : -1;
}

- (NSInteger)indexForURL:(NSURL *)url inParent:(NSString *)parent {
    if (!url || !_rows.count) return -1;
    NSInteger first = [self indexForURL:url];
    if (first < 0) return -1;
    if (!parent || [_rows[first][@"parent"] isEqual:parent]) return first;
    NSString *target = url.absoluteString;
    for (NSUInteger i = (NSUInteger)first + 1; i < _rows.count; i++) {
        if ([_rows[i][@"parent"] isEqual:parent] && [_rows[i][@"url"] isEqual:target]) return (NSInteger)i;
    }
    return -1;
}

- (NSURL *)destinationForURLString:(NSString *)raw {
    if (!raw.length) return nil;
    if (!_destinationCache) _destinationCache = [NSMutableDictionary dictionary];
    id cached = _destinationCache[raw];
    if (cached) return cached == NSNull.null ? nil : cached;
    NSURL *url = VeinBookmarkDestination(raw);
    _destinationCache[raw] = url ?: NSNull.null;
    return url;
}

- (void)reload:(NSNotification *)note {
    Bookmark selected = [self selected];
    [self reloadSelecting:selected];
    if (_table && !selected) [_table deselectAll:nil];
}

- (void)reloadSelecting:(Bookmark)bookmark {
    _rows = VeinReadBookmarks();
    [self invalidateCaches];
    [self refreshStar];
    if (_table) {
        _paths = FolderPaths(_rows);
        if (!_paths[_folder]) _folder = @"";
        FillFolders(_location, _rows, _paths, _folder, nil);
        [self filterSelecting:bookmark];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:VeinBookmarksDidReloadNotification object:self];
}

- (void)enumerateMatchesForQuery:(NSString *)query usingBlock:(BOOL (^)(NSString *, NSURL *))block {
    NSArray<Bookmark> *rows = _rows;
    if (!rows.count) return;
    NSString *folded = Fold(query);
    VeinBookmarkSearchIndex *index = [self searchIndex];
    [index enumerateMatchesForFoldedQuery:folded rows:rows usingBlock:^BOOL(NSUInteger idx) {
        Bookmark row = rows[idx];
        NSString *raw = row[@"url"];
        if (!raw) return YES;
        NSURL *url = [self destinationForURLString:raw];
        return !url || block(row[@"title"], url);
    }];
}

- (void)didShowWebView:(WKWebView *)view {
    if (_navigation) return;
    _navigation = [_browser featureOfClass:VeinNavigation.class];
    [_navigation addObserver:self forKeyPath:@"visibleDocumentURL"
                     options:NSKeyValueObservingOptionInitial context:NULL];
}

- (void)windowWillClose {
    [_navigation removeObserver:self forKeyPath:@"visibleDocumentURL"];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_sheet) [self dismiss:nil];
}

- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    [self refreshStar];
}

- (NSURL *)currentURL {
    return VeinBookmarkDestination(_navigation.visibleDocumentURL.absoluteString);
}

- (void)refreshStar {
    NSURL *url = [self currentURL];
    BOOL saved = [self indexForURL:url] >= 0;
    NSString *label = saved ? @"Edit Bookmark…" : @"Bookmark This Page…";
    _bookmarkItem.title = label;
    _star.enabled = url != nil;
    _star.image = [NSImage imageWithSystemSymbolName:saved ? @"star.fill" : @"star"
                            accessibilityDescription:label];
    _star.toolTip = label;
    _star.accessibilityLabel = label;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    NSWindow *window = _browser.window;
    return !window.attachedSheet && !window.miniaturized && (!NSApp.keyWindow || NSApp.keyWindow == window)
        && (item != _bookmarkItem || _star.enabled);
}

- (void)bookmarkPage:(id)sender {
    NSURL *url = [self currentURL];
    if (!url || _browser.window.attachedSheet) return;
    [self reload:nil];
    NSInteger index = [self indexForURL:url];
    [self editBookmark:index < 0 ? nil : _rows[index] page:url];
}

- (void)editSelected:(id)sender {
    Bookmark row = [self selected];
    if (row) [self editBookmark:row page:nil];
}

- (void)newFolder:(id)sender {
    _selectionBeforeCreation = [self selected];
    [self editBookmark:nil page:nil];
}

- (void)editBookmark:(Bookmark)row page:(NSURL *)page {
    [self detachTable];
    _snapshot = _rows;
    _original = row;
    BOOL folder = !page && !row[@"url"];
    _title = [VeinTextField textFieldWithString:row[@"title"] ?: (folder ? @"" : _browser.webView.title ?: @"")];
    _title.accessibilityLabel = @"Title";
    [_title.widthAnchor constraintEqualToConstant:410].active = YES;
    NSMutableArray *fields = [NSMutableArray arrayWithObject:@[[NSTextField labelWithString:@"Title"], _title]];
    if (!folder) {
        _url = [VeinTextField textFieldWithString:row[@"url"] ?: page.absoluteString];
        _url.accessibilityLabel = @"URL";
        _url.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [fields addObject:@[[NSTextField labelWithString:@"URL"], _url]];
    }
    _destination = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _destination.accessibilityLabel = @"Destination folder";
    [_destination.widthAnchor constraintEqualToConstant:410].active = YES;
    FillFolders(_destination, _snapshot, FolderPaths(_snapshot), row[@"parent"] ?: _folder,
                Subtree(_snapshot, row));
    [fields addObject:@[[NSTextField labelWithString:@"Folder"], _destination]];
    NSGridView *grid = [NSGridView gridViewWithViews:fields];
    grid.rowAlignment = NSGridRowAlignmentFirstBaseline;
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    cancel.keyEquivalent = @"\e";
    NSButton *save = [NSButton buttonWithTitle:@"Save" target:self action:@selector(save:)];
    save.keyEquivalent = @"\r";
    NSString *heading = folder ? (row ? @"Edit Folder" : @"New Folder") :
                                 (row ? @"Edit Bookmark" : @"Bookmark This Page");
    [self present:heading views:@[grid, [NSTextField labelWithString:@"Change folder with ⌥⌘↑ or ⌥⌘↓."]]
          buttons:@[cancel, save] focus:_title];
    _sheet.folderPicker = _destination;
}

- (BOOL)write:(NSArray<Bookmark> *)rows replacing:(NSArray<Bookmark> *)expected {
    NSError *error = nil;
    if (!VeinWriteBookmarks(expected, rows, &error)) {
        _message.stringValue = error.localizedDescription;
        return NO;
    }
    return YES;
}

- (void)save:(id)sender {
    if (!_snapshot || !_rows) {
        _message.stringValue = @"Couldn’t read bookmarks. Cancel and try again.";
        return;
    }
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSURL *url = VeinBookmarkDestination([_url.stringValue stringByTrimmingCharactersInSet:spaces]);
    if (_url && !url) {
        _message.stringValue = @"Enter an HTTP or HTTPS URL without a username or password.";
        [_sheet makeFirstResponder:_url];
        return;
    }
    NSString *title = [_title.stringValue stringByTrimmingCharactersInSet:spaces];
    if (!_url && !title.length) {
        _message.stringValue = @"Enter a folder name.";
        return;
    }
    NSString *parent = _destination.selectedItem.representedObject;
    // Notifications refresh _rows even during editing. Apply the edit to
    // the latest collection only if the original and destination still
    // match. Removal, unlike an edit, must keep the exact confirmed count.
    NSArray<Bookmark> *latest = _rows;
    if (parent.length && latest != _snapshot) {
        for (Bookmark folder in _snapshot) {
            if ([folder[@"id"] isEqual:parent] && ![latest containsObject:folder]) {
                _message.stringValue = @"Bookmarks changed. Cancel and try again.";
                return;
            }
        }
    }
    NSMutableArray<Bookmark> *rows = [latest mutableCopy];
    NSUInteger original = _original ? [rows indexOfObject:_original] : NSNotFound;
    NSInteger index = vein_bookmark_write_index(rows.count, _original != nil,
        original == NSNotFound ? -1 : (NSInteger)original, [self indexForURL:url inParent:parent]);
    if (index < 0) {
        _message.stringValue = index == -1 ? @"This URL is already bookmarked in that folder."
                                           : @"Bookmarks changed. Cancel and try again.";
        return;
    }
    NSMutableDictionary *item = [@{@"id": _original[@"id"] ?: NSUUID.UUID.UUIDString,
                                   @"parent": parent, @"title": title.length ? title : url.absoluteString} mutableCopy];
    if (url) item[@"url"] = url.absoluteString;
    rows[index] = item;
    if ([self write:rows replacing:latest]) {
        _folder = parent;
        if (!_original && !_url) _search.stringValue = @"";
        [self finishEditingSelecting:item];
    }
}

- (void)removeSelected:(id)sender {
    Bookmark row = [self selected];
    if (!row) return;
    if (row[@"url"]) {
        NSMutableArray *rows = [_rows mutableCopy];
        [rows removeObject:row];
        [self write:rows replacing:_rows];
        return;
    }
    [self detachTable];
    _snapshot = _rows;
    _original = row;
    _removing = Subtree(_snapshot, row);
    NSString *count = [NSString stringWithFormat:@"Permanently remove %lu %@, including this folder?",
        (unsigned long)_removing.count, _removing.count == 1 ? @"item" : @"items"];
    NSTextField *name = [NSTextField labelWithString:FolderPaths(_snapshot)[row[@"id"]]];
    name.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [name.widthAnchor constraintEqualToConstant:460].active = YES;
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    cancel.keyEquivalent = @"\e";
    NSButton *remove = [NSButton buttonWithTitle:@"Remove Folder" target:self action:@selector(confirmRemoval:)];
    remove.hasDestructiveAction = YES;
    [self present:@"Remove Folder" views:@[name, [NSTextField labelWithString:count]]
          buttons:@[cancel, remove] focus:cancel];
}

- (void)confirmRemoval:(id)sender {
    NSMutableArray *rows = [NSMutableArray array];
    for (Bookmark row in _snapshot) {
        if (![_removing containsObject:row[@"id"]]) [rows addObject:row];
    }
    // Looking for the deleted row leaves the list deselected.
    if ([self write:rows replacing:_snapshot]) [self finishEditingSelecting:_original];
}

- (void)showBookmarks:(id)sender {
    if (_browser.window.attachedSheet) return;
    _folder = @"";
    [self presentList:@"" selecting:nil];
}

- (void)presentList:(NSString *)query selecting:(Bookmark)bookmark {
    _location = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _location.accessibilityLabel = @"Current folder";
    _location.target = self;
    _location.action = @selector(changeFolder:);
    [_location.widthAnchor constraintEqualToConstant:365].active = YES;
    NSButton *create = [NSButton buttonWithTitle:@"New Folder…" target:self action:@selector(newFolder:)];
    NSStackView *folders = [NSStackView stackViewWithViews:@[[NSTextField labelWithString:@"Folder"], _location, create]];
    _search = [VeinSearchField new];
    _search.stringValue = query;
    _search.placeholderString = @"Search all folders by title or URL";
    _search.accessibilityLabel = @"Search bookmarks";
    _search.delegate = self;
    _table = [NSTableView new];
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.doubleAction = @selector(openSelected:);
    _table.accessibilityLabel = @"Bookmarks";
    for (NSString *key in @[@"title", @"url", @"parent"]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:key];
        column.title = [key isEqual:@"title"] ? @"Title" : [key isEqual:@"url"] ? @"URL" : @"Folder";
        column.width = [key isEqual:@"url"] ? 220 : 160;
        [_table addTableColumn:column];
    }
    NSScrollView *scroll = [NSScrollView new];
    [_search.widthAnchor constraintEqualToConstant:580].active = YES;
    scroll.documentView = _table;
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    [scroll.widthAnchor constraintEqualToConstant:580].active = YES;
    [scroll.heightAnchor constraintEqualToConstant:270].active = YES;
    _edit = [NSButton buttonWithTitle:@"Edit…" target:self action:@selector(editSelected:)];
    _edit.keyEquivalent = @"i";
    _edit.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    _edit.toolTip = @"Edit or move (⌘I)";
    _remove = [NSButton buttonWithTitle:@"Remove" target:self action:@selector(removeSelected:)];
    _newTab = [NSButton buttonWithTitle:@"Open in New Tab" target:self action:@selector(openSelected:)];
    _open = [NSButton buttonWithTitle:@"Open" target:self action:@selector(openSelected:)];
    _open.keyEquivalent = @"\r";
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(dismiss:)];
    done.keyEquivalent = @"\e";
    [self present:@"Bookmarks" views:@[folders, _search, scroll]
          buttons:@[_remove, _edit, done, _newTab, _open] focus:_search];
    _sheet.folderPicker = _location;
    [self reloadSelecting:bookmark];
}

- (void)changeFolder:(id)sender {
    _folder = _location.selectedItem.representedObject;
    _search.stringValue = @"";
    [self filterSelecting:nil];
}

- (void)controlTextDidChange:(NSNotification *)note {
    [self filterSelecting:nil];
}

- (void)filterSelecting:(Bookmark)bookmark {
    NSString *query = Fold(_search.stringValue);
    NSArray<Bookmark> *results;
    if (query.length) {
        NSArray<Bookmark> *rows = _rows;
        results = rows.count ? [[self searchIndex] matchingRowsForFoldedQuery:query rows:rows] : @[];
    } else {
        NSMutableArray<Bookmark> *inFolder = [NSMutableArray array];
        for (Bookmark row in _rows) {
            if ([row[@"parent"] isEqual:_folder]) [inFolder addObject:row];
        }
        results = inFolder;
    }
    _results = results;
    [_table reloadData];
    // Don't move Remove to another record if the selection just disappeared.
    NSUInteger index = bookmark ? [_results indexOfObject:bookmark] : 0;
    if (index < _results.count) {
        [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
        [_table scrollRowToVisible:index];
    } else {
        [_table deselectAll:nil];
    }
    _message.stringValue = !_rows ? @"Couldn’t read bookmarks." : _results.count ? @"" :
        query.length ? @"No matching bookmarks." : _folder.length ? @"This folder is empty." :
        @"No bookmarks yet. Press ⌘D on a page to add one.";
    [self updateSelection];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return _results.count;
}

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    Bookmark item = _results[row];
    NSString *value = item[column.identifier];
    if ([column.identifier isEqual:@"title"] && !item[@"url"]) {
        NSString *parent = item[@"parent"];
        NSUInteger start = parent.length ? ShortLabel(_paths[parent]).length + [@" › " length] : 0;
        value = [_paths[item[@"id"]] substringFromIndex:start];
    }
    if ([column.identifier isEqual:@"parent"]) value = _paths[item[@"parent"]];
    if ([column.identifier isEqual:@"url"] && !value) value = @"Folder";
    NSTextField *label = [NSTextField labelWithString:value];
    label.toolTip = [column.identifier isEqual:@"title"] && !item[@"url"] ? _paths[item[@"id"]] : value;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    return label;
}

- (Bookmark)selected {
    NSInteger index = _table.selectedRow;
    return index >= 0 && index < (NSInteger)_results.count ? _results[index] : nil;
}

- (void)tableViewSelectionDidChange:(NSNotification *)note {
    [self updateSelection];
}

- (void)updateSelection {
    Bookmark row = [self selected];
    _edit.enabled = _remove.enabled = row != nil;
    _newTab.enabled = VeinBookmarkDestination(row[@"url"]) != nil;
    _open.enabled = _newTab.enabled || (row && !row[@"url"]);
}

- (void)openSelected:(id)sender {
    if (sender == _table && _table.clickedRow < 0) return;
    Bookmark row = [self selected];
    if (row && !row[@"url"]) {
        [_location selectItemAtIndex:[_location indexOfItemWithRepresentedObject:row[@"id"]]];
        [self changeFolder:nil];
        return;
    }
    NSURL *url = VeinBookmarkDestination(row[@"url"]);
    if (!url) return;
    BOOL newTab = sender == _newTab;
    __weak VeinBrowser *owner = _browser;
    WKWebView *view = _browser.webView;
    _openAfterDismissal = ^{
        VeinBrowser *browser = owner;
        if (!view || browser.webView != view) return;
        if (newTab) {
            VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
            [tabs openRequest:[NSURLRequest requestWithURL:url] background:NO];
        } else {
            // Sheet clicks bypass the browser's event monitor. Allow a
            // fresh leave prompt even if the previous one was cancelled.
            [browser prepareForNavigationCommand];
            VeinNavigation *navigation = [browser featureOfClass:VeinNavigation.class];
            [navigation submitURL:url];
        }
        [browser.window makeFirstResponder:browser.webView];
    };
    [self endSheet:NSModalResponseOK];
}

- (void)present:(NSString *)heading views:(NSArray<NSView *> *)views
        buttons:(NSArray<NSButton *> *)buttons focus:(NSView *)focus {
    NSTextField *label = [NSTextField labelWithString:heading];
    label.font = [NSFont boldSystemFontOfSize:15];
    _message = [NSTextField labelWithString:@""];
    NSStackView *actions = [NSStackView stackViewWithViews:buttons];
    NSStackView *stack = [NSStackView stackViewWithViews:@[label]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 12;
    stack.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
    for (NSView *view in views) [stack addArrangedSubview:view];
    [stack addArrangedSubview:_message];
    [stack addArrangedSubview:actions];
    if (!_sheet) {
        _sheet = [[VeinBookmarkPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskTitled
                                              backing:NSBackingStoreBuffered defer:NO];
        _sheet.autorecalculatesKeyViewLoop = YES;
    }
    _sheet.preventsApplicationTerminationWhenModal = _table == nil;
    _sheet.title = heading;
    [_sheet setContentSize:stack.fittingSize];
    _sheet.contentView = stack;
    if (!_sheet.sheetParent) {
        dispatch_block_t restore = VeinCaptureFocus(_browser);
        [_browser.window beginSheet:_sheet completionHandler:^(NSModalResponse result) {
            dispatch_block_t open = self->_openAfterDismissal;
            self->_openAfterDismissal = nil;
            // AppKit finishes detaching this sheet after the completion
            // handler returns. A leave prompt needs the sheet slot free.
            if (result == NSModalResponseOK && open) dispatch_async(dispatch_get_main_queue(), open);
            else restore();
        }];
    }
    [_sheet makeFirstResponder:focus];
}

- (void)cancel:(id)sender {
    [self finishEditingSelecting:_original ?: _selectionBeforeCreation];
}

- (void)finishEditingSelecting:(Bookmark)selection {
    _original = nil;
    _selectionBeforeCreation = nil;
    _sheet.folderPicker = nil;
    _destination = nil;
    _snapshot = nil;
    _removing = nil;
    _title = _url = nil;
    if (_search) {
        [self presentList:_search.stringValue selecting:selection];
        if (!selection) [_table deselectAll:nil];
    } else {
        [self dismiss:nil];
    }
}

- (void)detachTable {
    // AppKit may still lay out the old content during a sheet animation.
    _table.delegate = nil;
    _table.dataSource = nil;
    _sheet.folderPicker = nil;
    _location = nil;
    _paths = nil;
    _table = nil;
    _results = nil;
}

- (void)dismiss:(id)sender {
    [self endSheet:NSModalResponseCancel];
}

- (void)endSheet:(NSModalResponse)result {
    [self detachTable];
    [_sheet.sheetParent endSheet:_sheet returnCode:result];
    _sheet = nil;
    _search = nil;
    _folder = nil;
}
@end
