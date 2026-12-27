#import "Editing.h"
#import "Menus.h"
#import "Tabs.h"
#import "Trust.h"

static VeinTabs *Tabs(VeinBrowser *browser) {
    return [browser featureOfClass:VeinTabs.class];
}

static NSArray<id<VeinFeature>> *DeferredProviders(VeinBrowser *browser) {
    NSMutableArray<id<VeinFeature>> *providers = [NSMutableArray array];
    for (id<VeinFeature> feature in browser.features) {
        if ([feature respondsToSelector:@selector(deferredURLForWebView:)]) [providers addObject:feature];
    }
    return providers;
}

static NSURL *DestinationFromProviders(NSArray<id<VeinFeature>> *providers, WKWebView *view) {
    for (id<VeinFeature> feature in providers) {
        NSURL *saved = [feature deferredURLForWebView:view];
        if (saved) return saved;
    }
    return view.URL;
}

static NSURL *Destination(VeinBrowser *browser, WKWebView *view) {
    for (id<VeinFeature> feature in browser.features) {
        if ([feature respondsToSelector:@selector(deferredURLForWebView:)]) {
            NSURL *saved = [feature deferredURLForWebView:view];
            if (saved) return saved;
        }
    }
    return view.URL;
}

static NSString *Address(NSURL *url) {
    if (![VeinTrust isWebURL:url]) return @"";
    if (!url.user && !url.password) return url.absoluteString;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    parts.user = nil;
    parts.password = nil;
    return parts.string ?: @"";
}

// A row is a snapshot, never an index into a mutable tab strip.
@interface VeinTabResult : NSObject
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic, weak) WKWebView *view;
@property(nonatomic) NSURL *destination;
@property(nonatomic) NSString *source;
@property(nonatomic) NSString *title;
@property(nonatomic) NSString *address;
@end

@implementation VeinTabResult
- (BOOL)stillShows:(WKWebView *)view destination:(NSURL *)url {
    return view && view == _view && (url == _destination || [url isEqual:_destination]);
}
@end

@interface VeinTabSearch : NSObject <VeinFeature, NSMenuItemValidation, NSTextFieldDelegate,
                                     NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation VeinTabSearch {
    __weak VeinBrowser *_browser;
    NSPanel *_sheet;
    NSTextField *_query;
    NSTableView *_table;
    NSTextField *_status;
    NSButton *_button;
    NSArray<VeinTabResult *> *_snapshot;
    NSArray<VeinTabResult *> *_results;
    NSSet<WKWebView *> *_observed;
    VeinTabResult *_chosen;
    NSString *_announcement;
    BOOL _refreshing;
    BOOL _snapshotPending;
}
VEIN_FEATURE(VeinTabSearch)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if (!(self = [super init])) return nil;
    _browser = browser;
    VeinAddMenuItem(VeinMenu(browser, @"Window"), @"Search Tabs…", @"A",
                    NSEventModifierFlagCommand | NSEventModifierFlagShift, self, @selector(show:));
    return self;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    NSWindow *window = _browser.window;
    return _browser.webView && !_sheet && !window.attachedSheet && !window.miniaturized &&
           (!NSApp.keyWindow || NSApp.keyWindow == window);
}

- (NSArray<VeinBrowser *> *)windows {
    if (!_browser) return @[];
    if (_browser.privateBrowsing) return @[_browser];
    return VeinBrowser.regularWindows;
}

- (void)observeViews:(NSSet<WKWebView *> *)views {
    for (WKWebView *view in _observed) {
        if ([views containsObject:view]) continue;
        [view removeObserver:self forKeyPath:@"title"];
        [view removeObserver:self forKeyPath:@"URL"];
    }
    for (WKWebView *view in views) {
        if ([_observed containsObject:view]) continue;
        [view addObserver:self forKeyPath:@"title" options:0 context:NULL];
        [view addObserver:self forKeyPath:@"URL" options:0 context:NULL];
    }
    _observed = views;
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                       change:(NSDictionary *)change context:(void *)context {
    if ([_observed containsObject:object]) [self scheduleRefresh];
    else [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (void)scheduleRefresh {
    if (_snapshotPending || !_sheet) return;
    _snapshotPending = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        VeinTabSearch *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_sheet || !strongSelf->_snapshotPending) return;
        strongSelf->_snapshotPending = NO;
        [strongSelf rebuildSnapshot];
        [strongSelf applyFilter:NO];
    });
}

- (void)flushPendingSnapshot {
    if (!_snapshotPending) return;
    _snapshotPending = NO;
    [self rebuildSnapshot];
}

- (void)changed:(NSNotification *)note {
    if ([note.name isEqual:VeinOpenBrowsersDidChangeNotification]) {
        if (!_browser.privateBrowsing) {
            _snapshotPending = NO;
            [self rebuildSnapshot];
            [self applyFilter:NO];
        }
        return;
    }
    for (VeinBrowser *browser in self.windows) {
        if (note.object != Tabs(browser)) continue;
        _snapshotPending = NO;
        [self rebuildSnapshot];
        [self applyFilter:NO];
        return;
    }
}

- (VeinTabResult *)selection {
    NSInteger row = _table.selectedRow;
    return row >= 0 && row < (NSInteger)_results.count ? _results[row] : nil;
}

- (void)rebuildSnapshot {
    NSMutableArray<VeinTabResult *> *snapshot = [NSMutableArray array];
    NSMutableSet<WKWebView *> *observed = [NSMutableSet set];
    NSUInteger number = 0;
    for (VeinBrowser *browser in self.windows) {
        number++;
        NSString *source = browser == _browser ? @"This Window" :
            [NSString stringWithFormat:@"Window %lu", number];
        VeinTabs *tabs = Tabs(browser);
        NSArray<id<VeinFeature>> *providers = DeferredProviders(browser);
        NSUInteger index = 0;
        for (WKWebView *view in tabs.webViews) {
            index++;
            [observed addObject:view];
            NSURL *url = DestinationFromProviders(providers, view);
            NSString *address = Address(url);
            NSString *title = view.title.length ? view.title : (address.length ? url.host : @"New Tab");
            if (!view.URL && address.length) title = [tabs titleForWebView:view];
            VeinTabResult *result = [VeinTabResult new];
            result.browser = browser;
            result.view = view;
            result.destination = url;
            result.title = title;
            result.address = address;
            result.source = [NSString stringWithFormat:@"%@ · Tab %lu", source, index];
            [snapshot addObject:result];
        }
    }
    [self observeViews:observed];
    _snapshot = snapshot;
}

- (void)applyFilter:(BOOL)newQuery {
    NSString *text = [_query.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    VeinTabResult *previous = self.selection;
    NSInteger oldRow = _table.selectedRow;
    NSInteger selected = -1;
    NSArray<VeinTabResult *> *matches;
    if (!text.length) {
        matches = _snapshot ?: @[];
        if (!newQuery && previous) {
            for (NSUInteger i = 0; i < matches.count; i++) {
                VeinTabResult *result = matches[i];
                if ([previous stillShows:result.view destination:result.destination]) {
                    selected = (NSInteger)i;
                    break;
                }
            }
        }
    } else {
        NSMutableArray<VeinTabResult *> *filtered = [NSMutableArray array];
        for (VeinTabResult *result in _snapshot) {
            if (![result.title localizedStandardContainsString:text] &&
                ![result.address localizedStandardContainsString:text]) continue;
            if (!newQuery && selected < 0 && [previous stillShows:result.view destination:result.destination]) {
                selected = (NSInteger)filtered.count;
            }
            [filtered addObject:result];
        }
        matches = filtered;
    }
    // Only typing chooses a new match. A close or navigation that takes
    // away the selection must leave Return harmless until another choice.
    if (newQuery && matches.count) selected = 0;
    _refreshing = YES;
    _results = matches;
    [_table reloadData];
    if (selected < 0) [_table deselectAll:nil];
    else {
        [self selectRow:selected];
        if (newQuery || selected != oldRow) [_table scrollRowToVisible:selected];
    }
    _refreshing = NO;
    // Background title churn must not interrupt a user reading the list.
    [self updateSelection:newQuery || (previous && selected < 0 && _sheet.keyWindow)];
}

- (void)selectRow:(NSInteger)row {
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
}

- (void)sheetBecameKey:(NSNotification *)note {
    [self updateSelection:YES];
}

- (void)updateSelection:(BOOL)announce {
    VeinTabResult *result = self.selection;
    _button.enabled = result != nil;
    NSString *message;
    if (result) {
        _status.stringValue = [NSString stringWithFormat:@"%ld of %lu", _table.selectedRow + 1, _results.count];
        message = [NSString stringWithFormat:@"%@, %@, %@, %@", _status.stringValue, result.source,
                   result.title, result.address];
    } else {
        message = _status.stringValue = _results.count ? @"Choose a tab" : @"No matching tabs";
    }
    if (!announce || !_sheet.sheetParent || [_announcement isEqual:message]) return;
    _announcement = message;
    NSAccessibilityPostNotificationWithUserInfo(_sheet, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey: message, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityMedium)});
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return _results.count;
}

- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    VeinTabResult *result = _results[row];
    if ([column.identifier isEqual:@"Title"]) return result.title;
    if ([column.identifier isEqual:@"Address"]) return result.address;
    return result.source;
}

- (NSString *)tableView:(NSTableView *)table toolTipForCell:(NSCell *)cell rect:(NSRectPointer)rect
            tableColumn:(NSTableColumn *)column row:(NSInteger)row mouseLocation:(NSPoint)point {
    if (row < 0 || row >= (NSInteger)_results.count) return nil;
    VeinTabResult *result = _results[row];
    if ([column.identifier isEqual:@"Location"]) return result.browser.window.title;
    return [self tableView:table objectValueForTableColumn:column row:row];
}

- (void)tableViewSelectionDidChange:(NSNotification *)note {
    if (!_refreshing) [self updateSelection:YES];
}

- (void)controlTextDidChange:(NSNotification *)note {
    [self flushPendingSnapshot];
    [self applyFilter:YES];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (command == @selector(insertNewline:)) [self activate:nil];
    else if (command == @selector(cancelOperation:)) [self cancel:nil];
    else if (command == @selector(moveDown:) || command == @selector(moveUp:)) {
        NSInteger last = (NSInteger)_results.count - 1;
        NSInteger next = _table.selectedRow + (command == @selector(moveDown:) ? 1 : -1);
        if (last >= 0) {
            [self selectRow:MAX(0, MIN(next, last))];
            [_table scrollRowToVisible:_table.selectedRow];
        }
    } else return NO;
    return YES;
}

- (void)activate:(id)sender {
    if (sender == _table && _table.clickedRow < 0) return;
    if (_snapshotPending) {
        [self flushPendingSnapshot];
        [self applyFilter:NO];
    }
    if (!self.selection) return;
    _chosen = self.selection;
    [_browser.window endSheet:_sheet returnCode:NSModalResponseOK];
}

- (void)cancel:(id)sender {
    [_browser.window endSheet:_sheet returnCode:NSModalResponseCancel];
}

- (BOOL)switchTo:(VeinTabResult *)result {
    // The sheet dismissal animation can outlive the destination.
    VeinBrowser *browser = result.browser;
    WKWebView *view = result.view;
    if (!browser || !view || ![self.windows containsObject:browser] ||
        browser.window.attachedSheet || ![Tabs(browser) containsWebView:view] ||
        ![result stillShows:view destination:Destination(browser, view)]) return NO;
    if (browser.window.miniaturized) [browser.window deminiaturize:nil];
    [browser.window makeKeyAndOrderFront:nil];
    [Tabs(browser) selectWebView:view];
    if (!view.hidden) [browser.window makeFirstResponder:view];
    return YES;
}

- (void)show:(NSMenuItem *)sender {
    if (![self validateMenuItem:sender]) return;
    dispatch_block_t restore = VeinCaptureFocus(_browser);
    [self buildSheet];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(sheetBecameKey:) name:NSWindowDidBecomeKeyNotification
                 object:_sheet];
    for (NSString *name in @[VeinOpenBrowsersDidChangeNotification, VeinTabsDidChangeNotification]) {
        [center addObserver:self selector:@selector(changed:) name:name object:nil];
    }
    _snapshotPending = NO;
    [self rebuildSnapshot];
    [self applyFilter:YES];
    [_browser.window beginSheet:_sheet completionHandler:^(NSModalResponse response) {
        VeinTabResult *choice = response == NSModalResponseOK ? self->_chosen : nil;
        [center removeObserver:self];
        [self observeViews:nil];
        self->_sheet = nil;
        self->_query = nil;
        self->_table = nil;
        self->_button = nil;
        self->_status = nil;
        self->_snapshot = nil;
        self->_results = nil;
        self->_chosen = nil;
        self->_announcement = nil;
        self->_snapshotPending = NO;
        if (!self->_browser) return;
        if (!choice) restore();
        else dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_browser && ![self switchTo:choice]) restore();
        });
    }];
}

- (void)windowWillClose {
    if (_sheet) [self cancel:nil];
    _browser = nil;
}

- (void)buildSheet {
    _sheet = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 760, 400)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _sheet.title = @"Search Tabs";
    _sheet.preventsApplicationTerminationWhenModal = NO;
    _sheet.restorable = NO;
    _sheet.autorecalculatesKeyViewLoop = YES;
    _query = [VeinTextField textFieldWithString:@""];
    _query.placeholderString = @"Search by title or address";
    _query.accessibilityLabel = @"Search tabs";
    _query.usesSingleLineMode = YES;
    _query.delegate = self;
    _sheet.initialFirstResponder = _query;

    _table = [NSTableView new];
    _table.accessibilityLabel = @"Open tabs";
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    for (NSString *name in @[@"Location", @"Title", @"Address"]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:name];
        column.title = name;
        column.editable = NO;
        column.width = [name isEqual:@"Location"] ? 160 : 230;
        [column.dataCell setLineBreakMode:NSLineBreakByTruncatingMiddle];
        [_table addTableColumn:column];
    }
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.doubleAction = @selector(activate:);
    NSScrollView *scroll = [NSScrollView new];
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.documentView = _table;

    _status = [NSTextField labelWithString:@""];
    _status.textColor = NSColor.secondaryLabelColor;
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    cancel.keyEquivalent = @"\e";
    _button = [NSButton buttonWithTitle:@"Switch to Tab" target:self action:@selector(activate:)];
    _button.keyEquivalent = @"\r";
    NSStackView *actions = [NSStackView stackViewWithViews:@[_status, [NSView new], cancel, _button]];
    NSStackView *stack = [NSStackView stackViewWithViews:@[_query, scroll, actions]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = _sheet.contentView;
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
        [_query.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [scroll.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [actions.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
    ]];
}
@end
