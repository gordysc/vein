#import "History.h"
#import "Menus.h"
#import "Navigation.h"
#import "Profile.h"

extern bool vein_history_record(bool persistent, bool finishedCommit, bool webURL, bool credentials);
extern bool vein_history_matches(const void *title, size_t titleLength, const void *url,
                                 size_t urlLength, const void *query, size_t queryLength);

static char TitleContext;
static NSString *const VisitsKey = @"history.visits";
static NSNotificationName const HistoryChanged = @"VeinHistoryChanged";

static NSArray<NSDictionary *> *ReadVisits(void) {
    NSError *error = nil;
    id visits = [VeinProfile objectForKey:VisitsKey error:&error];
    if (error) return nil;
    if (!visits) return @[];
    if (![visits isKindOfClass:NSArray.class]) return nil;
    for (NSDictionary *visit in visits) {
        if (![visit isKindOfClass:NSDictionary.class] ||
            ![visit[@"id"] isKindOfClass:NSString.class] ||
            ![visit[@"title"] isKindOfClass:NSString.class] ||
            ![visit[@"time"] isKindOfClass:NSDate.class] ||
            ![visit[@"url"] isKindOfClass:NSString.class]) return nil;
        NSURL *url = [NSURL URLWithString:visit[@"url"]];
        if (![VeinTrust isWebURL:url] || url.user || url.password) return nil;
    }
    return visits;
}

static BOOL WriteVisits(NSArray *visits, NSError **error) {
    if (![VeinProfile setObject:visits.count ? visits : nil forKey:VisitsKey error:error]) return NO;
    [NSNotificationCenter.defaultCenter postNotificationName:HistoryChanged object:nil];
    return YES;
}

static NSData *Fold(NSString *text) {
    NSString *folded = [text stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                                               locale:NSLocale.currentLocale];
    return [folded dataUsingEncoding:NSUTF8StringEncoding];
}

@interface VeinHistory () <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSMapTable<WKWebView *, WKNavigation *> *commits;
@property(nonatomic) NSMapTable<WKWebView *, NSString *> *pendingTitles;
@property(nonatomic) NSPanel *sheet;
@property(nonatomic) NSURL *destination;
@property(nonatomic) NSSearchField *search;
@property(nonatomic) NSTableView *table;
@property(nonatomic) NSTextField *status;
@property(nonatomic) NSButton *openButton;
@property(nonatomic) NSButton *deleteButton;
@property(nonatomic) NSArray<NSDictionary *> *visits;
@property(nonatomic) NSArray<NSDictionary *> *results;
@end

@implementation VeinHistory
VEIN_FEATURE(VeinHistory)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _commits = [NSMapTable weakToStrongObjectsMapTable];
        _pendingTitles = [NSMapTable weakToStrongObjectsMapTable];
        VeinAddMenuItem(VeinMenu(browser, @"History"), @"Show All History", @"y",
                        NSEventModifierFlagCommand, self, @selector(showHistory:));
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh:)
                                                   name:HistoryChanged object:nil];
    }
    return self;
}

- (void)stopWaitingForTitle:(WKWebView *)view {
    if ([self.pendingTitles objectForKey:view]) {
        [view removeObserver:self forKeyPath:@"title" context:&TitleContext];
        [self.pendingTitles removeObjectForKey:view];
    }
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    [self stopWaitingForTitle:view];
    if (navigation) [self.commits setObject:navigation forKey:view];
    else [self.commits removeObjectForKey:view];
}

- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if ([self.commits objectForKey:view] == navigation) [self.commits removeObjectForKey:view];
}

- (void)willCloseWebView:(WKWebView *)view {
    [self stopWaitingForTitle:view];
    [self.commits removeObjectForKey:view];
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    BOOL finished = navigation && [self.commits objectForKey:view] == navigation;
    if (finished) [self.commits removeObjectForKey:view];
    VeinTrust *trust = [self.browser featureOfClass:VeinTrust.class];
    NSURL *url = [trust committedURLForWebView:view];
    if (!vein_history_record(view.configuration.websiteDataStore.isPersistent, finished,
                             [VeinTrust isWebURL:url], url.user || url.password)) return;

    NSString *title = [view.title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // WebKit can use the original address as the title for an untitled page.
    BOOL hasCredentials = view.URL.user || view.URL.password;
    BOOL waitForTitle = !title.length && !hasCredentials;
    if (!title.length || hasCredentials) title = url.absoluteString;
    NSDictionary *visit = @{@"id": NSUUID.UUID.UUIDString, @"time": NSDate.date,
                            @"url": url.absoluteString, @"title": title};
    NSArray *visits = ReadVisits();
    if (!visits || !WriteVisits([visits arrayByAddingObject:visit], NULL)) {
        self.status.stringValue = @"Couldn’t save this visit.";
    } else if (waitForTitle) {
        [self.pendingTitles setObject:visit[@"id"] forKey:view];
        [view addObserver:self forKeyPath:@"title" options:0 context:&TitleContext];
    }
}

// Short pages can finish before WebKit publishes their title. Only update
// the original row, and never recreate a visit deleted in the meantime.
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if (context != &TitleContext) {
        [super observeValueForKeyPath:path ofObject:object change:change context:context];
        return;
    }
    WKWebView *view = object;
    NSString *title = [view.title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!title.length) return;
    NSString *visitID = [self.pendingTitles objectForKey:view];
    [self stopWaitingForTitle:view];
    if (view.URL.user || view.URL.password) return;
    NSMutableArray *visits = [ReadVisits() mutableCopy];
    if (!visits || !visitID) return;
    NSUInteger index = [[visits valueForKey:@"id"] indexOfObject:visitID];
    if (index == NSNotFound) return;
    NSMutableDictionary *visit = [visits[index] mutableCopy];
    visit[@"title"] = title;
    visits[index] = visit;
    WriteVisits(visits, NULL);
}

+ (BOOL)clearHistoryWithError:(NSError **)error {
    return WriteVisits(nil, error);
}

- (NSDictionary *)selection {
    NSInteger index = self.table.selectedRow;
    return index >= 0 && index < (NSInteger)self.results.count ? self.results[index] : nil;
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
    for (NSDictionary *visit in self.visits.reverseObjectEnumerator) {
        if (query.length) {
            NSData *title = Fold(visit[@"title"]);
            NSData *url = Fold(visit[@"url"]);
            if (!vein_history_matches(title.bytes, title.length, url.bytes, url.length,
                                      query.bytes, query.length)) continue;
        }
        if ([visit[@"id"] isEqual:selectedID]) selected = matches.count;
        [matches addObject:visit];
    }
    self.results = matches;
    [self.table reloadData];
    if (selected >= 0) {
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:selected] byExtendingSelection:NO];
    } else {
        [self.table deselectAll:nil];
    }
    [self updateActions];
    self.status.stringValue = !self.visits ? @"Couldn’t read history." : matches.count ? @"" :
        query.length ? @"No matching visits" : @"No history yet";
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return self.results.count;
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    id value = self.results[row][column.identifier];
    if ([value isKindOfClass:NSDate.class]) {
        return [NSDateFormatter localizedStringFromDate:value dateStyle:NSDateFormatterMediumStyle
                                              timeStyle:NSDateFormatterMediumStyle];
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
    // Re-read before writing. Other tabs and windows can visit the same URL
    // while the sheet is open. Only remove the selected visit.
    NSMutableArray *visits = [ReadVisits() mutableCopy];
    NSUInteger index = [[visits valueForKey:@"id"] indexOfObject:selectedID];
    if (!visits) {
        self.status.stringValue = @"Couldn’t read history.";
    } else if (index == NSNotFound) {
        [self refresh:nil];
    } else {
        [visits removeObjectAtIndex:index];
        if (!WriteVisits(visits, NULL)) self.status.stringValue = @"Couldn’t delete this visit.";
    }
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

- (void)showHistory:(id)sender {
    if (self.sheet || self.browser.window.attachedSheet) return;
    dispatch_block_t restoreFocus = VeinCaptureFocus(self.browser);
    self.sheet = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 760, 440)
                                           styleMask:NSWindowStyleMaskTitled
                                             backing:NSBackingStoreBuffered defer:NO];
    self.sheet.title = @"History";
    self.search = [NSSearchField new];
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
        [self.table addTableColumn:column];
    }
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.target = self;
    self.table.doubleAction = @selector(openVisit:);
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
        if (url) {
            VeinNavigation *navigation = [self.browser featureOfClass:VeinNavigation.class];
            [navigation openURL:url];
        } else {
            restoreFocus();
        }
    }];
}

- (void)windowWillClose {
    [self dismiss:nil];
    for (WKWebView *view in self.pendingTitles.keyEnumerator.allObjects) [self stopWaitingForTitle:view];
    [self.commits removeAllObjects];
}
@end
