#import "History.h"
#import "Editing.h"
#import "Menus.h"
#import "Navigation.h"
#import "Profile.h"

extern bool vein_history_record(bool persistent, bool finishedCommit, bool webURL, bool credentials);
extern uint64_t vein_history_search_batch(const void *corpus, size_t corpusLength,
                                          const uint64_t *offsets, size_t offsetsCount,
                                          const void *query, size_t queryLength,
                                          uint64_t *outIndices, size_t outCapacity);
extern uint64_t vein_history_prune(uint64_t count);
extern bool vein_history_url_fits(uint64_t bytes);
extern bool vein_history_redirect(bool automatic, bool replaced, bool changedURL, double seconds);

static char TitleContext;
static NSString *const VisitsKey = @"history.visits";
NSNotificationName const VeinHistoryDidChangeNotification = @"VeinHistoryChanged";
static NSNotificationName const HistoryCleared = @"VeinHistoryCleared";

@interface VeinHistorySearchIndex : NSObject {
@public
    NSArray<NSDictionary *> *visits;
    NSMutableData *corpus;
    NSMutableData *offsets;
}
- (instancetype)initWithVisits:(NSArray<NSDictionary *> *)visits;
@end

// All windows share a single profile on the main thread. Only this feature
// writes the visits key. Publish a new snapshot only after a successful save.
static NSArray<NSDictionary *> *snapshot;
static VeinHistorySearchIndex *searchIndex;

static void SetSnapshot(NSArray<NSDictionary *> *next) {
    snapshot = next;
    searchIndex = nil;
}

static void AppendFolded(NSMutableData *corpus, NSString *text, NSLocale *locale) {
    NSString *folded = [text stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                                               locale:locale];
    NSUInteger byteLen = [folded lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (!byteLen) return;
    NSUInteger start = corpus.length;
    [corpus increaseLengthBy:byteLen];
    NSUInteger used = 0;
    [folded getBytes:(uint8_t *)corpus.mutableBytes + start
           maxLength:byteLen
          usedLength:&used
            encoding:NSUTF8StringEncoding
             options:0
               range:NSMakeRange(0, folded.length)
      remainingRange:NULL];
    if (used != byteLen) corpus.length = start + used;
}

@implementation VeinHistorySearchIndex
- (instancetype)initWithVisits:(NSArray<NSDictionary *> *)rows {
    if ((self = [super init])) {
        visits = rows;
        NSUInteger count = rows.count;
        corpus = [NSMutableData dataWithCapacity:count * 96];
        offsets = [NSMutableData dataWithLength:(2 * count + 1) * sizeof(uint64_t)];
        uint64_t *bounds = offsets.mutableBytes;
        bounds[0] = 0;
        NSLocale *locale = NSLocale.currentLocale;
        for (NSUInteger i = 0; i < count; i++) {
            @autoreleasepool {
                NSDictionary *visit = rows[count - 1 - i];
                AppendFolded(corpus, visit[@"title"], locale);
                bounds[2 * i + 1] = corpus.length;
                AppendFolded(corpus, visit[@"url"], locale);
                bounds[2 * i + 2] = corpus.length;
            }
        }
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(localeDidChange:)
                                                   name:NSCurrentLocaleDidChangeNotification
                                                 object:nil];
    }
    return self;
}

- (void)localeDidChange:(NSNotification *)notification {
    if (searchIndex == self) searchIndex = nil;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
@end

static VeinHistorySearchIndex *SearchIndexForVisits(NSArray<NSDictionary *> *visits) {
    if (searchIndex && searchIndex->visits == visits) return searchIndex;
    VeinHistorySearchIndex *index = [[VeinHistorySearchIndex alloc] initWithVisits:visits];
    if (visits == snapshot) searchIndex = index;
    return index;
}

static NSString *PageTitle(NSString *title) {
    if (title.length > 512) {
        NSUInteger end = [title rangeOfComposedCharacterSequenceAtIndex:512].location;
        title = [title substringToIndex:end];
    }
    return [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSArray<NSDictionary *> *ReadVisits(void) {
    if (snapshot) return snapshot;
    NSError *error = nil;
    id visits = [VeinProfile objectForKey:VisitsKey error:&error];
    if (error || (visits && ![visits isKindOfClass:NSArray.class])) return nil;
    NSArray *raw = visits;
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:MIN(raw.count, 1000)];
    for (NSUInteger i = raw.count; i > 0; i--) {
        if (vein_history_prune(kept.count + 1) > 0) break;
        @autoreleasepool {
            NSDictionary *visit = raw[i - 1];
            if (![visit isKindOfClass:NSDictionary.class] ||
                ![visit[@"id"] isKindOfClass:NSString.class] ||
                ![visit[@"title"] isKindOfClass:NSString.class] ||
                ![visit[@"time"] isKindOfClass:NSDate.class] ||
                ![visit[@"url"] isKindOfClass:NSString.class]) continue;
            if (!vein_history_url_fits([visit[@"url"] lengthOfBytesUsingEncoding:NSUTF8StringEncoding])) continue;
            NSURL *url = [NSURL URLWithString:visit[@"url"]];
            if (![VeinTrust isWebURL:url] || url.user || url.password) continue;
            [kept addObject:visit];
        }
    }
    for (NSUInteger lo = 0, hi = kept.count; lo + 1 < hi; lo++, hi--) {
        [kept exchangeObjectAtIndex:lo withObjectAtIndex:hi - 1];
    }
    SetSnapshot([kept copy]);
    return snapshot;
}

static BOOL WriteVisits(NSArray *visits, NSError **error) {
    if (![VeinProfile setObject:visits.count ? visits : nil forKey:VisitsKey error:error]) return NO;
    SetSnapshot([visits copy] ?: @[]);
    if (!visits) [NSNotificationCenter.defaultCenter postNotificationName:HistoryCleared object:nil];
    [NSNotificationCenter.defaultCenter postNotificationName:VeinHistoryDidChangeNotification object:nil];
    return YES;
}

// A nil title deletes the visit. A late title must never recreate a deleted
// or expired visit, even when another tab visited the same URL.
static BOOL UpdateVisit(NSString *visitID, NSString *title) {
    NSArray *visits = ReadVisits();
    if (!visits) return NO;
    for (NSUInteger i = visits.count; i > 0; i--) {
        NSDictionary *visit = visits[i - 1];
        if (![visit[@"id"] isEqual:visitID]) continue;
        NSMutableArray *updated = [visits mutableCopy];
        if (title) {
            NSMutableDictionary *row = [visit mutableCopy];
            row[@"title"] = title;
            updated[i - 1] = [row copy];
        } else {
            [updated removeObjectAtIndex:i - 1];
        }
        return WriteVisits(updated, NULL);
    }
    return YES;
}

@interface VeinHistoryPage : NSObject
@property(nonatomic) WKNavigation *provisional;
@property(nonatomic) WKNavigation *commit;
@property(nonatomic) WKBackForwardListItem *item;
@property(nonatomic) NSString *visitID;
@property(nonatomic) NSURL *url;
@property(nonatomic) NSTimeInterval finishedAt;
@property(nonatomic) NSTimeInterval startedAt;
@property(nonatomic) BOOL redirectCandidate;
@property(nonatomic) BOOL automatic;
@property(nonatomic) BOOL hasCredentials;
@property(nonatomic) NSURL *pendingTitleURL;
@end
@implementation VeinHistoryPage
@end

static NSData *Fold(NSString *text) {
    NSString *folded = [text stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                                               locale:NSLocale.currentLocale];
    return [folded dataUsingEncoding:NSUTF8StringEncoding];
}

@interface VeinHistory () <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuItemValidation>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, VeinHistoryPage *> *pages;
@property(nonatomic) NSPanel *sheet;
@property(nonatomic) NSURL *destination;
@property(nonatomic) NSSearchField *search;
@property(nonatomic) NSTableView *table;
@property(nonatomic) NSTextField *status;
@property(nonatomic) NSButton *openButton;
@property(nonatomic) NSButton *deleteButton;
@property(nonatomic) NSArray<NSDictionary *> *visits;
@property(nonatomic) NSArray<NSDictionary *> *results;
@property(nonatomic) NSDateFormatter *dateFormatter;
@end

@implementation VeinHistory
VEIN_FEATURE(VeinHistory)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _pages = [NSMapTable weakToStrongObjectsMapTable];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resetTracking:)
                                                   name:HistoryCleared object:nil];
        VeinAddMenuItem(VeinMenu(browser, @"History"), @"Show All History", @"y",
                        NSEventModifierFlagCommand, self, @selector(showHistory:));
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh:)
                                                   name:VeinHistoryDidChangeNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resetDateFormatter:)
                                                   name:NSCurrentLocaleDidChangeNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resetDateFormatter:)
                                                   name:NSSystemTimeZoneDidChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)stopWaitingForTitle:(WKWebView *)view {
    VeinHistoryPage *page = [self.pages objectForKey:view];
    if (page.pendingTitleURL) {
        [view removeObserver:self forKeyPath:@"title" context:&TitleContext];
        page.pendingTitleURL = nil;
    }
}

- (void)transferWebView:(WKWebView *)view toFeature:(VeinHistory *)destination {
    if ([self.pages objectForKey:view].pendingTitleURL) {
        [view removeObserver:self forKeyPath:@"title" context:&TitleContext];
        [view addObserver:destination forKeyPath:@"title" options:0 context:&TitleContext];
    }
    VeinMoveRecord(self.pages, destination.pages, view);
}

- (void)willCloseWebView:(WKWebView *)view {
    [self stopWaitingForTitle:view];
    [self.pages removeObjectForKey:view];
}

// Clearing also invalidates provisional and committed loads that have yet
// to finish. A fresh provisional navigation is required to start recording.
- (void)resetTracking:(NSNotification *)notification {
    for (WKWebView *view in self.pages.keyEnumerator.allObjects) [self willCloseWebView:view];
}

- (void)webView:(WKWebView *)view willAllowNavigationAction:(WKNavigationAction *)action {
    VeinHistoryPage *page = [self.pages objectForKey:view];
    // replaceState can rewrite the current item before an automatic
    // submission or replacement. Compare against the live item. The final
    // destination may differ even if the first request repeats this URL.
    BOOL candidate = action.navigationType == WKNavigationTypeOther ||
                     action.navigationType == WKNavigationTypeFormSubmitted;
    page.redirectCandidate = candidate && [view.URL isEqual:view.backForwardList.currentItem.URL];
}

- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    if (!view.configuration.websiteDataStore.isPersistent) return;
    VeinHistoryPage *page = [self.pages objectForKey:view];
    if (!page) {
        page = [VeinHistoryPage new];
        [self.pages setObject:page forKey:view];
    }
    // Further server redirects can trigger additional policy callbacks.
    // Freeze the initiating action and its timing once per navigation.
    page.automatic = page.redirectCandidate;
    page.startedAt = NSProcessInfo.processInfo.systemUptime;
    page.provisional = navigation;
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    VeinHistoryPage *page = [self.pages objectForKey:view];
    if (!navigation || page.provisional != navigation) return;
    [self stopWaitingForTitle:view];
    VeinTrust *trust = [self.browser featureOfClass:VeinTrust.class];
    NSURL *url = [trust committedURLForWebView:view];
    WKBackForwardListItem *item = view.backForwardList.currentItem;
    if (page.visitID && url && vein_history_redirect(page.automatic, item && item == page.item,
                                                     ![url isEqual:page.url], page.startedAt - page.finishedAt)) {
        if (!UpdateVisit(page.visitID, nil)) self.status.stringValue = @"Couldn’t remove a redirect.";
    }
    page.redirectCandidate = NO;
    page.provisional = nil;
    page.commit = navigation;
    page.item = item;
    page.url = url;
    page.hasCredentials = view.URL.user || view.URL.password;
    page.visitID = nil;
}

- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    VeinHistoryPage *page = [self.pages objectForKey:view];
    if (page.commit == navigation) page.commit = nil;
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    VeinHistoryPage *page = [self.pages objectForKey:view];
    BOOL finished = navigation && page.commit == navigation;
    if (finished) page.commit = nil;
    NSURL *url = page.url;
    if (!vein_history_record(view.configuration.websiteDataStore.isPersistent, finished,
                             [VeinTrust isWebURL:url], url.user || url.password)) return;

    if (!vein_history_url_fits([url.absoluteString lengthOfBytesUsingEncoding:NSUTF8StringEncoding])) return;
    page.finishedAt = NSProcessInfo.processInfo.systemUptime;
    // replaceState can clean up the address before finish. It retains the
    // committed item, whereas pushState moves to another route. Avoid
    // WebKit's title fallback for a credential-bearing address.
    BOOL sameItem = page.item && view.backForwardList.currentItem == page.item;
    BOOL useTitle = !page.hasCredentials && !view.URL.user && !view.URL.password &&
                    ([view.URL isEqual:url] || sameItem);
    NSString *title = useTitle ? PageTitle(view.title) : nil;
    NSDictionary *visit = @{@"id": NSUUID.UUID.UUIDString, @"time": NSDate.date,
                            @"url": url.absoluteString, @"title": title.length ? title : url.absoluteString};
    NSMutableArray *visits = [ReadVisits() mutableCopy];
    [visits addObject:visit];
    [visits removeObjectsInRange:NSMakeRange(0, vein_history_prune(visits.count))];
    if (!visits || !WriteVisits(visits, NULL)) {
        self.status.stringValue = @"Couldn’t save this visit.";
        return;
    }
    page.visitID = visit[@"id"];
    if (useTitle && !title.length && view.URL) {
        page.pendingTitleURL = view.URL;
        [view addObserver:self forKeyPath:@"title" options:0 context:&TitleContext];
    }
}

// Short pages can finish before WebKit publishes their title.
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if (context != &TitleContext) {
        [super observeValueForKeyPath:path ofObject:object change:change context:context];
        return;
    }
    WKWebView *view = object;
    VeinHistoryPage *page = [self.pages objectForKey:view];
    NSString *title = PageTitle(view.title);
    if (!title.length) return;
    BOOL sameURL = [view.URL isEqual:page.pendingTitleURL];
    [self stopWaitingForTitle:view];
    if (sameURL) UpdateVisit(page.visitID, title);
}

+ (void)enumerateMatchesForQuery:(NSString *)query usingBlock:(BOOL (^)(NSString *, NSURL *))block {
    NSArray<NSDictionary *> *visits = ReadVisits();
    NSUInteger count = visits.count;
    if (!count) return;
    NSData *folded = Fold(query);
    if (!folded.length) {
        for (NSDictionary *visit in visits.reverseObjectEnumerator) {
            NSURL *url = [NSURL URLWithString:visit[@"url"]];
            if (url && !block(visit[@"title"], url)) break;
        }
        return;
    }
    VeinHistorySearchIndex *index = SearchIndexForVisits(visits);
    const uint8_t *corpus = index->corpus.bytes;
    size_t corpusLen = index->corpus.length;
    const uint64_t *offsets = index->offsets.bytes;
    uint64_t batch[64];
    NSUInteger start = 0;
    size_t capacity = 8;
    while (start < count) {
        size_t rem = count - start;
        uint64_t found = vein_history_search_batch(corpus, corpusLen,
                                                   offsets + 2 * start, 2 * rem + 1,
                                                   folded.bytes, folded.length,
                                                   batch, capacity);
        for (uint64_t i = 0; i < found; i++) {
            NSDictionary *visit = visits[count - 1 - (start + (NSUInteger)batch[i])];
            NSURL *url = [NSURL URLWithString:visit[@"url"]];
            if (url && !block(visit[@"title"], url)) return;
        }
        if (found < capacity) break;
        start += (NSUInteger)batch[found - 1] + 1;
        capacity = 64;
    }
}

+ (BOOL)clearHistoryWithError:(NSError **)error {
    return WriteVisits(nil, error);
}

- (NSDictionary *)selection {
    NSInteger index = self.table.selectedRow;
    return index >= 0 && index < (NSInteger)self.results.count ? self.results[index] : nil;
}

- (void)resetDateFormatter:(NSNotification *)notification {
    self.dateFormatter = nil;
    if (!self.table) return;
    if ([notification.name isEqual:NSCurrentLocaleDidChangeNotification] && self.search.stringValue.length) {
        [self filterVisits];
    } else {
        [self.table reloadData];
    }
}

- (NSDateFormatter *)visitDateFormatter {
    if (!self.dateFormatter) {
        NSDateFormatter *formatter = [NSDateFormatter new];
        formatter.dateStyle = NSDateFormatterMediumStyle;
        formatter.timeStyle = NSDateFormatterMediumStyle;
        formatter.locale = NSLocale.currentLocale;
        formatter.timeZone = NSTimeZone.defaultTimeZone;
        self.dateFormatter = formatter;
    }
    return self.dateFormatter;
}

- (void)refresh:(id)sender {
    if (!self.sheet) return;
    self.visits = ReadVisits();
    [self filterVisits];
}

- (void)filterVisits {
    NSString *selectedID = self.selection[@"id"];
    NSData *query = Fold(self.search.stringValue);
    NSMutableArray *matches = [NSMutableArray array];
    NSInteger selected = -1;
    NSUInteger count = self.visits.count;
    if (count) {
        if (!query.length) {
            for (NSDictionary *visit in self.visits.reverseObjectEnumerator) {
                if ([visit[@"id"] isEqual:selectedID]) selected = matches.count;
                [matches addObject:visit];
            }
        } else {
            VeinHistorySearchIndex *index = SearchIndexForVisits(self.visits);
            uint64_t stackOut[1024];
            NSMutableData *heapOut = count > 1024 ? [NSMutableData dataWithLength:count * sizeof(uint64_t)] : nil;
            uint64_t *outIndices = heapOut ? heapOut.mutableBytes : stackOut;
            uint64_t found = vein_history_search_batch(index->corpus.bytes, index->corpus.length,
                                                       index->offsets.bytes, 2 * count + 1,
                                                       query.bytes, query.length,
                                                       outIndices, count);
            for (uint64_t i = 0; i < found; i++) {
                NSDictionary *visit = self.visits[count - 1 - (NSUInteger)outIndices[i]];
                if ([visit[@"id"] isEqual:selectedID]) selected = matches.count;
                [matches addObject:visit];
            }
        }
    }
    self.results = matches;
    [self.table reloadData];
    if (selected >= 0) {
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:selected] byExtendingSelection:NO];
    } else {
        [self.table deselectAll:nil];
    }
    [self updateActions];
    if (!self.visits) self.status.stringValue = @"Couldn’t read history.";
    else if (!matches.count) self.status.stringValue = query.length ? @"No matching visits" : @"No history yet";
    else self.status.stringValue = @"Vein keeps the 1,000 most recent visits.";
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return self.results.count;
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    id value = self.results[row][column.identifier];
    if ([value isKindOfClass:NSDate.class]) {
        return [self.visitDateFormatter stringFromDate:value];
    }
    return value;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    [self updateActions];
}

- (void)updateActions {
    self.openButton.enabled = self.deleteButton.enabled = self.selection != nil;
}

- (void)controlTextDidChange:(NSNotification *)notification {
    [self filterVisits];
}

- (void)deleteVisit:(id)sender {
    NSString *selectedID = self.selection[@"id"];
    if (!selectedID) return;
    if (!UpdateVisit(selectedID, nil)) self.status.stringValue = @"Couldn’t delete this visit.";
}

- (void)doubleClick:(NSTableView *)table {
    if (table.clickedRow >= 0) [self openVisit:table];
}

- (void)openVisit:(id)sender {
    NSString *url = self.selection[@"url"];
    if (!url) return;
    self.destination = [NSURL URLWithString:url];
    [self.sheet.sheetParent endSheet:self.sheet returnCode:NSModalResponseOK];
}

- (void)dismiss:(id)sender {
    [self.sheet.sheetParent endSheet:self.sheet returnCode:NSModalResponseCancel];
}

- (BOOL)canShowHistory {
    NSWindow *window = self.browser.window;
    return window && !window.miniaturized && !window.attachedSheet && !self.sheet &&
           (!NSApp.keyWindow || NSApp.keyWindow == window);
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return self.canShowHistory;
}

- (void)showHistory:(id)sender {
    if (!self.canShowHistory) return;
    dispatch_block_t restoreFocus = VeinCaptureFocus(self.browser);
    self.sheet = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 760, 440)
                                           styleMask:NSWindowStyleMaskTitled
                                             backing:NSBackingStoreBuffered defer:NO];
    self.sheet.title = @"History";
    self.sheet.preventsApplicationTerminationWhenModal = NO;
    self.search = [VeinSearchField new];
    self.search.placeholderString = @"Search titles and URLs";
    self.search.accessibilityLabel = @"Search history";

    self.table = [NSTableView new];
    self.table.accessibilityLabel = @"History";
    self.table.usesAlternatingRowBackgroundColors = YES;
    self.table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    for (NSString *key in @[@"title", @"url", @"time"]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:key];
        column.title = @{@"title": @"Title", @"url": @"Destination", @"time": @"Visited"}[key];
        column.width = [key isEqual:@"url"] ? 310 : 195;
        column.minWidth = 100;
        column.editable = NO;
        [self.table addTableColumn:column];
    }
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.target = self;
    self.table.doubleAction = @selector(doubleClick:);
    NSScrollView *scroll = [NSScrollView new];
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.documentView = self.table;

    self.status = [NSTextField labelWithString:@""];
    self.status.textColor = NSColor.secondaryLabelColor;
    self.deleteButton = [NSButton buttonWithTitle:@"Delete Visit" target:self action:@selector(deleteVisit:)];
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(dismiss:)];
    done.keyEquivalent = @"\e";
    self.openButton = [NSButton buttonWithTitle:@"Open" target:self action:@selector(openVisit:)];
    self.openButton.keyEquivalent = @"\r";
    NSStackView *actions = [NSStackView stackViewWithViews:@[self.deleteButton, self.status,
                                                            [NSView new], done, self.openButton]];
    NSStackView *stack = [NSStackView stackViewWithViews:@[self.search, scroll, actions]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = self.sheet.contentView;
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
        [self.search.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [scroll.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [actions.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
    ]];
    self.search.delegate = self;
    [self refresh:nil];
    self.sheet.initialFirstResponder = self.search;
    [self.browser.window beginSheet:self.sheet completionHandler:^(NSModalResponse response) {
        NSURL *url = response == NSModalResponseOK ? self.destination : nil;
        self.destination = nil;
        self.sheet = nil;
        self.search = nil;
        self.table = nil;
        self.status = nil;
        self.openButton = nil;
        self.deleteButton = nil;
        self.visits = nil;
        self.results = nil;
        self.dateFormatter = nil;
        if (url) {
            // Let AppKit detach the sheet before requesting another leave
            // prompt. A menu action may have bypassed the window's event monitor.
            WKWebView *view = self.browser.webView;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!view || view != self.browser.webView) return;
                [self.browser prepareForNavigationCommand];
                VeinNavigation *navigation = [self.browser featureOfClass:VeinNavigation.class];
                if ([navigation submitURL:url]) [self.browser.window makeFirstResponder:view];
                else restoreFocus();
            });
        } else {
            restoreFocus();
        }
    }];
}

- (void)windowWillClose {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    self.dateFormatter = nil;
    [self dismiss:nil];
    [self resetTracking:nil];
}
@end
