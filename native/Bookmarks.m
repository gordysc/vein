#import "Bookmarks.h"
#import "Editing.h"
#import "Menus.h"
#import "Navigation.h"
#import "Profile.h"
#import "Tabs.h"
#import "Trust.h"

extern bool vein_bookmark_destination(const char *, size_t, bool, bool, int64_t);
extern bool vein_bookmark_matches(const char *, size_t, const char *, size_t, const char *, size_t);
extern int64_t vein_bookmark_write_index(int64_t, bool, int64_t, int64_t);

static NSString *const Key = @"bookmarks.items.v1";
static NSNotificationName const Changed = @"VeinBookmarksChanged";
typedef NSDictionary<NSString *, NSString *> *Bookmark;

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

static NSURL *Destination(NSString *text) {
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

static NSString *Fold(NSString *text) {
    return [text.precomposedStringWithCanonicalMapping
        stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                            locale:NSLocale.currentLocale];
}

static NSArray<Bookmark> *ReadBookmarks(void) {
    NSError *error = nil;
    id records = [VeinProfile objectForKey:Key error:&error];
    if (error) return nil;
    if (!records) return @[];
    if (![records isKindOfClass:NSArray.class]) return nil;
    for (id row in records) {
        if (![row isKindOfClass:NSDictionary.class] || ![row[@"title"] isKindOfClass:NSString.class] ||
            ![row[@"url"] isKindOfClass:NSString.class]) return nil;
    }
    return records;
}

static NSInteger IndexForURL(NSArray<Bookmark> *rows, NSURL *url) {
    if (url) {
        for (NSUInteger i = 0; i < rows.count; i++) {
            if ([rows[i][@"url"] isEqual:url.absoluteString]) return i;
        }
    }
    return -1;
}

@interface VeinBookmarks () <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@end

@implementation VeinBookmarks {
    __weak VeinBrowser *_browser;
    __weak VeinNavigation *_navigation;
    NSButton *_star;
    NSMenuItem *_bookmarkItem;
    NSArray<Bookmark> *_rows;
    NSPanel *_sheet;
    NSTextField *_message;
    NSTextField *_title;
    NSTextField *_url;
    Bookmark _original;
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
    [self reload:nil];
    return self;
}

- (void)reload:(NSNotification *)note {
    [self reloadSelecting:[self selected]];
}

- (void)reloadSelecting:(Bookmark)bookmark {
    _rows = ReadBookmarks();
    [self refreshStar];
    if (_table) [self filterSelecting:bookmark];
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
    return Destination(_navigation.visibleDocumentURL.absoluteString);
}

- (void)refreshStar {
    NSURL *url = [self currentURL];
    BOOL saved = IndexForURL(_rows, url) >= 0;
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
    NSInteger index = IndexForURL(_rows, url);
    [self editBookmark:index < 0 ? nil : _rows[index] page:url];
}

- (void)editSelected:(id)sender {
    Bookmark row = [self selected];
    if (row) [self editBookmark:row page:nil];
}

- (void)editBookmark:(Bookmark)row page:(NSURL *)page {
    [self detachTable];
    _original = row;
    _title = [VeinTextField textFieldWithString:row[@"title"] ?: _browser.webView.title ?: @""];
    _url = [VeinTextField textFieldWithString:row[@"url"] ?: page.absoluteString];
    _title.accessibilityLabel = @"Title";
    _url.accessibilityLabel = @"URL";
    _url.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [_title.widthAnchor constraintEqualToConstant:410].active = YES;
    NSGridView *grid = [NSGridView gridViewWithViews:@[
        @[[NSTextField labelWithString:@"Title"], _title],
        @[[NSTextField labelWithString:@"URL"], _url]
    ]];
    grid.rowAlignment = NSGridRowAlignmentFirstBaseline;
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    cancel.keyEquivalent = @"\e";
    NSButton *save = [NSButton buttonWithTitle:@"Save" target:self action:@selector(save:)];
    save.keyEquivalent = @"\r";
    [self present:row ? @"Edit Bookmark" : @"Bookmark This Page" views:@[grid]
          buttons:@[cancel, save] focus:_title];
}

- (BOOL)write:(NSArray<Bookmark> *)rows {
    NSError *error = nil;
    if (![VeinProfile setObject:rows forKey:Key error:&error]) {
        _message.stringValue = @"Couldn’t save changes. Try again.";
        return NO;
    }
    [NSNotificationCenter.defaultCenter postNotificationName:Changed object:nil];
    return YES;
}

- (void)save:(id)sender {
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSURL *url = Destination([_url.stringValue stringByTrimmingCharactersInSet:spaces]);
    if (!url) {
        _message.stringValue = @"Enter an HTTP or HTTPS URL without a username or password.";
        [_sheet makeFirstResponder:_url];
        return;
    }
    NSMutableArray<Bookmark> *rows = [ReadBookmarks() mutableCopy];
    if (!rows) {
        _message.stringValue = @"Couldn’t read bookmarks. Try again.";
        return;
    }
    NSUInteger original = _original ? [rows indexOfObject:_original] : NSNotFound;
    NSInteger index = vein_bookmark_write_index(rows.count, _original != nil,
        original == NSNotFound ? -1 : (NSInteger)original, IndexForURL(rows, url));
    if (index < 0) {
        _message.stringValue = index == -1 ? @"This URL is already bookmarked."
                                           : @"This bookmark changed. Cancel and reopen it.";
        return;
    }
    NSString *title = [_title.stringValue stringByTrimmingCharactersInSet:spaces];
    rows[index] = @{@"title": title.length ? title : url.absoluteString, @"url": url.absoluteString};
    if ([self write:rows]) [self finishEditingSelecting:rows[index]];
}

- (void)removeSelected:(id)sender {
    Bookmark row = [self selected];
    if (!row) return;
    NSMutableArray<Bookmark> *rows = [ReadBookmarks() mutableCopy];
    if (![rows containsObject:row]) {
        [self reload:nil];
        _message.stringValue = @"Couldn’t remove that bookmark.";
        return;
    }
    [rows removeObject:row];
    [self write:rows];
}

- (void)showBookmarks:(id)sender {
    if (_browser.window.attachedSheet) return;
    [self presentList:@"" selecting:nil];
}

- (void)presentList:(NSString *)query selecting:(Bookmark)bookmark {
    _search = [VeinSearchField new];
    _search.stringValue = query;
    _search.placeholderString = @"Search by title or URL";
    _search.accessibilityLabel = @"Search bookmarks";
    _search.delegate = self;
    _table = [NSTableView new];
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.doubleAction = @selector(openSelected:);
    _table.accessibilityLabel = @"Bookmarks";
    for (NSString *key in @[@"title", @"url"]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:key];
        column.title = [key isEqual:@"title"] ? @"Title" : @"URL";
        column.width = [key isEqual:@"title"] ? 235 : 315;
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
    _remove = [NSButton buttonWithTitle:@"Remove" target:self action:@selector(removeSelected:)];
    _newTab = [NSButton buttonWithTitle:@"Open in New Tab" target:self action:@selector(openSelected:)];
    _open = [NSButton buttonWithTitle:@"Open" target:self action:@selector(openSelected:)];
    _open.keyEquivalent = @"\r";
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(dismiss:)];
    done.keyEquivalent = @"\e";
    [self present:@"Bookmarks" views:@[_search, scroll]
          buttons:@[_remove, _edit, done, _newTab, _open] focus:_search];
    [self reloadSelecting:bookmark];
}

- (void)controlTextDidChange:(NSNotification *)note {
    [self filterSelecting:nil];
}

- (void)filterSelecting:(Bookmark)bookmark {
    NSString *query = Fold(_search.stringValue);
    NSMutableArray<Bookmark> *results = [NSMutableArray array];
    for (Bookmark row in _rows) {
        NSString *title = Fold(row[@"title"]);
        NSString *url = Fold(row[@"url"]);
        if (vein_bookmark_matches(UTF8(title), UTF8(url), UTF8(query))) [results addObject:row];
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
        _rows.count ? @"No matching bookmarks." : @"No bookmarks yet. Press ⌘D on a page to add one.";
    [self updateSelection];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return _results.count;
}

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSTextField *label = [NSTextField labelWithString:_results[row][column.identifier]];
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
    _open.enabled = _newTab.enabled = Destination(row[@"url"]) != nil;
}

- (void)openSelected:(id)sender {
    if (sender == _table && _table.clickedRow < 0) return;
    NSURL *url = Destination([self selected][@"url"]);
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
        _sheet = [[NSPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskTitled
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
    [self finishEditingSelecting:_original];
}

- (void)finishEditingSelecting:(Bookmark)selection {
    _original = nil;
    _title = _url = nil;
    if (_search) {
        [self presentList:_search.stringValue selecting:selection];
    } else {
        [self dismiss:nil];
    }
}

- (void)detachTable {
    // AppKit may still lay out the old content during a sheet animation.
    _table.delegate = nil;
    _table.dataSource = nil;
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
}
@end
