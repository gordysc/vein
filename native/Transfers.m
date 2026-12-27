#import "Transfers.h"
#import "Menus.h"
#import "Navigation.h"
#import <copyfile.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

extern bool vein_upload_allowed(bool confirmed, bool multiple, uint64_t count);
extern bool vein_safe_download_name(const char *bytes, size_t length);
extern bool vein_download_response(int64_t status, bool canShow, const char *disposition, size_t length);
extern bool vein_download_prompt(bool foreground, bool initiated, bool spent);
extern bool vein_download_retry(const char *method, size_t length, bool hasCredentials);
extern uint8_t vein_transfer_state(uint8_t current, uint8_t requested);

typedef NS_ENUM(uint8_t, VeinTransferState) {
    VeinDownloading = 1, VeinCancelled, VeinFailed, VeinCompleted
};

static NSString *Source(NSURL *url) {
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!parts.encodedHost.length) return @"";
    NSString *port = parts.port ? [@":" stringByAppendingString:parts.port.stringValue] : @"";
    return [NSString stringWithFormat:@"%@://%@%@", parts.scheme, parts.encodedHost, port];
}

// NSSavePanel confirms an overwrite before returning its URL. Bind that
// approval to the exact file version, including changes made in place.
static NSArray *FileVersion(NSURL *url) {
    struct stat st;
    if (lstat(url.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode)) return nil;
    return @[@(st.st_dev), @(st.st_ino), @(st.st_ctimespec.tv_sec), @(st.st_ctimespec.tv_nsec)];
}

static NSURL *StagingDirectory(NSURL *destination) {
    NSString *folder = [@".vein-" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSURL *directory = [destination.URLByDeletingLastPathComponent URLByAppendingPathComponent:folder isDirectory:YES];
    return mkdir(directory.fileSystemRepresentation, 0700) == 0 ? directory : nil;
}

static NSURL *Payload(NSURL *directory) {
    return [directory URLByAppendingPathComponent:@"payload" isDirectory:NO];
}

static void DiscardStaging(NSURL *directory) {
    // Never recursively remove a tree of unexpected contents.
    if (!directory) return;
    unlink(Payload(directory).fileSystemRepresentation);
    rmdir(directory.fileSystemRepresentation);
}

@interface VeinTransfer : NSObject <WKDownloadDelegate>
@property(nonatomic, weak) VeinTransfers *owner;
@property(nonatomic) WKDownload *download;
@property(nonatomic) WKWebsiteDataStore *store;
@property(nonatomic) NSURL *retryURL;
@property(nonatomic) WKWebView *retryView;
@property(nonatomic) NSString *source;
@property(nonatomic) NSURL *destination;
@property(nonatomic) NSArray *approvedVersion;
@property(nonatomic, weak) WKWebView *originatingView;
@property(nonatomic) NSString *suggestion;
@property(nonatomic) NSURL *stagingDirectory;
@property(nonatomic) NSURL *incomingDirectory;
@property(nonatomic) BOOL received;
@property(atomic) BOOL copyCancelled;
@property(nonatomic) VeinTransferState state;
@property(nonatomic, readonly) NSStackView *row;
@property(nonatomic, readonly) NSTextField *title;
@property(nonatomic, readonly) NSTextField *detail;
@property(nonatomic, readonly) NSButton *button;
@property(nonatomic, readonly) NSButton *saveAs;
@property(nonatomic, copy) dispatch_block_t deferredDestination;
- (instancetype)initWithOwner:(VeinTransfers *)owner view:(WKWebView *)view download:(WKDownload *)download;
- (NSView *)ensureRowView;
- (void)detachRowView;
- (void)updateProgress;
- (void)cancel;
@end

@interface VeinTransfers () <NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic, weak) WKWebView *uploadView;
@property(nonatomic) NSSavePanel *picker;
@property(nonatomic) NSMutableArray<VeinTransfer *> *items;
@property(nonatomic) NSMutableSet<VeinTransfer *> *activeTransfers;
@property(nonatomic) NSHashTable<WKWebView *> *prompted;
@property(nonatomic) NSStackView *shelf;
@property(nonatomic) NSScrollView *scrollView;
@property(nonatomic) NSTableView *tableView;
@property(nonatomic) NSTextField *emptyLabel;
@property(nonatomic) NSTimer *progressTimer;
@property(nonatomic) NSByteCountFormatter *byteFormatter;
@property(nonatomic, copy) dispatch_block_t restoreFocus;
- (void)transferDidStartProgress:(VeinTransfer *)item;
- (void)transferDidStopProgress:(VeinTransfer *)item;
@end

@implementation VeinTransfers
VEIN_FEATURE(VeinTransfers)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if ((self = [super init])) {
        _browser = browser;
        _items = [NSMutableArray array];
        _activeTransfers = [NSMutableSet set];
        _prompted = NSHashTable.weakObjectsHashTable;
        _byteFormatter = [NSByteCountFormatter new];
        _byteFormatter.countStyle = NSByteCountFormatterCountStyleFile;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(quit:)
            name:NSApplicationWillTerminateNotification object:NSApp];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(rearm:)
            name:VeinUserInteraction object:nil];
        VeinAddMenuItem(VeinMenu(browser, @"View"), @"Show Downloads", @"l",
                        NSEventModifierFlagOption | NSEventModifierFlagCommand,
                        self, @selector(showDownloads:));
    }
    return self;
}

- (void)updateProgressTimer {
    BOOL shouldRun = self.browser != nil && self.shelf != nil && !self.shelf.hidden && self.activeTransfers.count > 0;
    if (shouldRun && !self.progressTimer) {
        __weak VeinTransfers *weakSelf = self;
        self.progressTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(__unused NSTimer *timer) {
            [weakSelf syncVisibleProgress];
        }];
    } else if (!shouldRun && self.progressTimer) {
        [self.progressTimer invalidate];
        self.progressTimer = nil;
    }
}

- (void)transferDidStartProgress:(VeinTransfer *)item {
    if (!item) return;
    [self.activeTransfers addObject:item];
    [self updateProgressTimer];
}

- (void)transferDidStopProgress:(VeinTransfer *)item {
    if (!item) return;
    [self.activeTransfers removeObject:item];
    [self updateProgressTimer];
}

- (void)syncVisibleProgress {
    if (!self.shelf || self.shelf.hidden || !self.activeTransfers.count || !self.items.count) return;
    NSUInteger count = self.items.count;
    NSRect visibleRect = self.scrollView.documentVisibleRect;
    if (NSIsEmptyRect(visibleRect)) {
        NSUInteger limit = count < 4 ? count : 4;
        for (NSUInteger row = 0; row < limit; row++) {
            VeinTransfer *item = self.items[count - 1 - row];
            if ([self.activeTransfers containsObject:item]) [item updateProgress];
        }
        return;
    }
    NSRange visibleRows = [self.tableView rowsInRect:visibleRect];
    for (NSUInteger row = visibleRows.location; row < NSMaxRange(visibleRows) && row < count; row++) {
        VeinTransfer *item = self.items[count - 1 - row];
        if ([self.activeTransfers containsObject:item]) [item updateProgress];
    }
}

- (void)scrollViewBoundsDidChange:(NSNotification *)notification {
    [self syncVisibleProgress];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)self.items.count;
}

- (BOOL)tableView:(NSTableView *)tableView shouldSelectRow:(NSInteger)row {
    return NO;
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    NSUInteger count = self.items.count;
    if (row < 0 || (NSUInteger)row >= count) return nil;
    VeinTransfer *item = self.items[count - 1 - (NSUInteger)row];
    if ([self.activeTransfers containsObject:item]) [item updateProgress];
    return [item ensureRowView];
}

- (void)showDownloads:(id)sender {
    if (!self.shelf) {
        NSButton *close = [NSButton buttonWithTitle:@"Hide Downloads" target:self action:@selector(hideDownloads:)];
        NSScrollView *scroll = [NSScrollView new];
        scroll.hasVerticalScroller = YES;
        scroll.autohidesScrollers = YES;
        scroll.drawsBackground = NO;
        scroll.contentView.postsBoundsChangedNotifications = YES;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(scrollViewBoundsDidChange:)
                                                   name:NSViewBoundsDidChangeNotification
                                                 object:scroll.contentView];
        NSTableView *table = [NSTableView new];
        table.headerView = nil;
        table.backgroundColor = NSColor.clearColor;
        table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
        table.allowsEmptySelection = YES;
        table.allowsColumnSelection = NO;
        table.allowsMultipleSelection = NO;
        table.focusRingType = NSFocusRingTypeNone;
        table.refusesFirstResponder = YES;
        table.style = NSTableViewStylePlain;
        table.rowHeight = 38;
        table.intercellSpacing = NSMakeSize(0, 4);
        table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"transfer"];
        column.resizingMask = NSTableColumnAutoresizingMask;
        [table addTableColumn:column];
        table.dataSource = self;
        table.delegate = self;
        scroll.documentView = table;
        self.scrollView = scroll;
        self.tableView = table;
        self.emptyLabel = [NSTextField labelWithString:@"No downloads in this window"];
        self.emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [scroll addSubview:self.emptyLabel];
        self.shelf = [NSStackView stackViewWithViews:@[scroll, close]];
        self.shelf.edgeInsets = NSEdgeInsetsMake(6, 10, 6, 10);
        [self.browser.bottomRows addArrangedSubview:self.shelf];
        [NSLayoutConstraint activateConstraints:@[
            [self.shelf.widthAnchor constraintEqualToAnchor:self.browser.bottomRows.widthAnchor],
            [scroll.heightAnchor constraintEqualToConstant:90],
            [self.emptyLabel.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:4],
            [self.emptyLabel.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:4],
        ]];
    }
    self.emptyLabel.hidden = self.items.count > 0;
    self.shelf.hidden = NO;
    [self syncVisibleProgress];
    [self updateProgressTimer];
    if (sender) {
        if (!self.restoreFocus) self.restoreFocus = VeinCaptureFocus(self.browser);
        NSButton *button = nil;
        if (self.items.count) {
            [self.tableView scrollRowToVisible:0];
            [self.tableView layoutSubtreeIfNeeded];
            button = self.items.lastObject.button;
        }
        if (!button || button.hidden || !button.window) button = self.shelf.arrangedSubviews.lastObject;
        [self.browser.window makeFirstResponder:button];
    }
}

- (void)hideDownloads:(id)sender {
    self.shelf.hidden = YES;
    [self updateProgressTimer];
    if (self.restoreFocus) self.restoreFocus();
    else if (!self.browser.webView.hidden) [self.browser.window makeFirstResponder:self.browser.webView];
    self.restoreFocus = nil;
}

- (void)presentPicker:(NSSavePanel *)picker completion:(void (^)(BOOL))completion {
    self.picker = picker;
    [picker beginSheetModalForWindow:self.browser.window completionHandler:^(NSModalResponse result) {
        BOOL confirmed = self.browser && self.picker == picker && result == NSModalResponseOK;
        if (self.picker == picker) {
            self.picker = nil;
            self.uploadView = nil;
        }
        completion(confirmed);
        [self resumeDeferredDestinations];
    }];
}

- (void)webView:(WKWebView *)view runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters
        initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> *))completion {
    WKSecurityOrigin *origin = frame.securityOrigin;
    if (view != self.browser.webView || self.picker || self.browser.window.attachedSheet ||
        !origin.host.length || !([origin.protocol isEqual:@"http"] || [origin.protocol isEqual:@"https"])) {
        completion(nil);
        return;
    }
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection;
    NSString *port = origin.port ? [NSString stringWithFormat:@":%ld", (long)origin.port] : @"";
    panel.message = [NSString stringWithFormat:@"Choose files to share with %@://%@%@",
                     origin.protocol, origin.host, port];
    self.uploadView = view;
    [self presentPicker:panel completion:^(BOOL confirmed) {
        NSArray *urls = confirmed ? panel.URLs : nil;
        completion(vein_upload_allowed(confirmed, parameters.allowsMultipleSelection, urls.count) ? urls : nil);
    }];
}

- (void)chooseDestinationForName:(NSString *)name source:(NSString *)source completion:(void (^)(NSURL *))completion {
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.message = [NSString stringWithFormat:@"Download from %@", source];
    panel.nameFieldStringValue = name;
    panel.extensionHidden = NO;
    [self presentPicker:panel completion:^(BOOL confirmed) {
        completion(confirmed ? panel.URL : nil);
    }];
}

- (void)rearm:(NSNotification *)notification {
    if (notification.object == self.browser.webView) [self.prompted removeObject:notification.object];
}

- (BOOL)wasUserInitiated:(WKDownload *)download {
    if (@available(macOS 15.2, *)) return download.userInitiated;
    return NO;
}

- (BOOL)canOfferDownload:(WKDownload *)download from:(WKWebView *)view {
    if (!vein_download_prompt(view && view == self.browser.webView, [self wasUserInitiated:download],
                              [self.prompted containsObject:view])) return NO;
    [self.prompted addObject:view];
    return YES;
}

- (void)quit:(NSNotification *)notification {
    [self windowWillClose];
}

- (BOOL)canTransferWebView:(WKWebView *)view {
    // Keep an edited tab from moving into this window between sheet
    // dismissal and the close reply on the next run loop turn.
    return !self.confirmingClose;
}

- (BOOL)windowShouldClose {
    // Also veto Quit while a window-level decision is outstanding, even
    // if the last download has finished since the sheet was presented.
    return !self.confirmingClose;
}

- (void)setConfirmingClose:(BOOL)confirming {
    _confirmingClose = confirming;
    if (!confirming) [self resumeDeferredDestinations];
}

- (void)resumeDeferredDestinations {
    // Let AppKit detach the sheet and let any follow-up close decision
    // take over. A cancelled transfer resolves its callback in end:reason:.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.confirmingClose) return;
        for (VeinTransfer *item in self.items.copy) {
            if (self.picker) break;
            dispatch_block_t resume = item.deferredDestination;
            item.deferredDestination = nil;
            if (resume) resume();
        }
    });
}

+ (NSSet *)pendingDownloads:(NSArray<VeinBrowser *> *)browsers acceptedOnly:(BOOL)accepted {
    NSMutableSet *pending = [NSMutableSet set];
    for (VeinBrowser *browser in browsers) {
        VeinTransfers *transfers = [browser featureOfClass:self];
        for (VeinTransfer *item in transfers.items) {
            // A retry can be waiting for WebKit to provide its WKDownload.
            // Received bytes awaiting Save As are still at risk, too.
            if (item.state == VeinDownloading && (!accepted || item.destination || item.retryView)) {
                [pending addObject:item.retryView ?: (id)item.download];
            }
        }
    }
    return pending;
}

+ (NSApplicationTerminateReply)confirmClosing:(NSArray<VeinBrowser *> *)browsers
                                    quitting:(BOOL)quitting reply:(void (^)(BOOL))reply {
    NSSet *pending = [self pendingDownloads:browsers acceptedOnly:NO];
    if (!pending.count) return NSTerminateNow;
    VeinBrowser *owner = nil;
    for (VeinBrowser *browser in browsers) {
        if (!browser.window.attachedSheet) { owner = browser; break; }
    }
    if (!owner) return NSTerminateCancel;
    VeinTransfers *transfers = [owner featureOfClass:self];
    NSWindow *window = owner.window;
    if (transfers.confirmingClose) return NSTerminateCancel;

    // A single generic Quit warning covers every window without moving
    // private names, paths or origins into another window.
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Cancel unfinished downloads?";
    alert.informativeText = quitting
        ? @"Quitting Vein will cancel unfinished downloads in all windows."
        : @"Closing this window will cancel its unfinished downloads.";
    [alert addButtonWithTitle:@"Keep Downloading"];
    [alert addButtonWithTitle:quitting ? @"Cancel Downloads and Quit" : @"Cancel Downloads and Close"];
    transfers.confirmingClose = YES;
    [window makeKeyAndOrderFront:nil];
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
        [NSRunLoop.mainRunLoop performInModes:@[NSRunLoopCommonModes] block:^{
            transfers.confirmingClose = NO;
            // Ask again for a new user-approved transfer, but don't let
            // unsolicited, unaccepted responses repeatedly veto a close.
            NSArray *current = quitting ? VeinBrowser.openBrowsers : @[owner];
            BOOL approved = response == NSAlertSecondButtonReturn && owner.webView;
            if (approved && ![[self pendingDownloads:current acceptedOnly:YES] isSubsetOfSet:pending]) {
                NSApplicationTerminateReply next = [self confirmClosing:current quitting:quitting reply:reply];
                if (next == NSTerminateLater) return;
                approved = next == NSTerminateNow;
            }
            reply(approved);
        }];
    }];
    return NSTerminateLater;
}

- (void)willHideWebView:(WKWebView *)view {
    if (view != self.uploadView) return;
    NSSavePanel *panel = self.picker;
    self.picker = nil;
    self.uploadView = nil;
    [panel cancel:nil];
}

- (void)transferWebView:(WKWebView *)view toFeature:(VeinTransfers *)destination {
    // Downloads stay on their original shelf. Moving must not rearm prompts.
    if ([self.prompted containsObject:view]) {
        [destination.prompted addObject:view];
        [self.prompted removeObject:view];
    }
}

- (void)willCloseWebView:(WKWebView *)view {
    [self willHideWebView:view];
}

- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    [self willHideWebView:view];
}

- (void)windowWillClose {
    [self.progressTimer invalidate];
    self.progressTimer = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    self.browser = nil;
    [self.picker cancel:nil];
    for (VeinTransfer *item in self.items) [item cancel];
    [self.items removeAllObjects];
    [self.activeTransfers removeAllObjects];
    self.tableView.dataSource = nil;
    self.tableView.delegate = nil;
    [self.shelf removeFromSuperview];
    self.shelf = nil;
    self.scrollView = nil;
    self.tableView = nil;
    self.emptyLabel = nil;
    self.restoreFocus = nil;
}

- (BOOL)webView:(WKWebView *)view shouldDownloadAction:(WKNavigationAction *)action {
    return action.shouldPerformDownload && [VeinTrust isWebURL:action.request.URL];
}

- (BOOL)webView:(WKWebView *)view shouldDownloadResponse:(WKNavigationResponse *)navigation {
    if (![navigation.response isKindOfClass:NSHTTPURLResponse.class] ||
        ![VeinTrust isWebURL:navigation.response.URL]) return NO;
    NSHTTPURLResponse *response = (id)navigation.response;
    NSString *header = [response valueForHTTPHeaderField:@"Content-Disposition"];
    NSString *kind = [[header componentsSeparatedByString:@";"].firstObject.lowercaseString
                      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return vein_download_response(response.statusCode, navigation.canShowMIMEType,
                                  kind.UTF8String, [kind lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
}

- (void)addDownload:(WKDownload *)download from:(WKWebView *)view {
    if (!self.browser) {
        [download cancel:nil];
        return;
    }
    // Bound window history even when a page repeatedly requests files.
    if (self.items.count >= 100) {
        NSUInteger evictIndex = NSNotFound;
        for (NSUInteger i = 0; i < self.items.count; i++) {
            if (self.items[i].state != VeinDownloading) { evictIndex = i; break; }
        }
        if (evictIndex == NSNotFound) {
            [download cancel:nil];
            return;
        }
        VeinTransfer *oldest = self.items[evictIndex];
        [self.activeTransfers removeObject:oldest];
        [oldest detachRowView];
        [self.items removeObjectAtIndex:evictIndex];
    }
    [self showDownloads:nil];
    VeinTransfer *item = [[VeinTransfer alloc] initWithOwner:self view:view download:download];
    [self.items addObject:item];
    self.emptyLabel.hidden = YES;
    [self.tableView reloadData];
    [self.tableView scrollPoint:NSZeroPoint];
}

- (void)webView:(WKWebView *)view navigationAction:(WKNavigationAction *)action didBecomeDownload:(WKDownload *)download {
    [self addDownload:download from:view];
}

- (void)webView:(WKWebView *)view navigationResponse:(WKNavigationResponse *)response didBecomeDownload:(WKDownload *)download {
    [self addDownload:download from:view];
}
@end

static int CopyProgress(__unused int what, int stage, __unused copyfile_state_t state,
                        __unused const char *source, __unused const char *target, void *context) {
    VeinTransfer *item = (__bridge VeinTransfer *)context;
    // CONTINUE on a write error would ask copyfile to retry it indefinitely.
    return stage == COPYFILE_ERR || item.copyCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE;
}

@interface VeinTransfer ()
@property(nonatomic) NSStackView *row;
@property(nonatomic) NSTextField *title;
@property(nonatomic) NSTextField *detail;
@property(nonatomic) NSButton *button;
@property(nonatomic) NSButton *saveAs;
@property(nonatomic) NSString *titleText;
@property(nonatomic) NSString *titleToolTip;
@property(nonatomic) NSString *detailText;
@property(nonatomic) NSString *detailToolTip;
@property(nonatomic) NSString *buttonTitle;
@property(nonatomic) NSString *buttonAccessibilityLabel;
@property(nonatomic) BOOL buttonHidden;
@property(nonatomic) NSString *saveAsAccessibilityLabel;
@property(nonatomic) BOOL saveAsHidden;
@property(nonatomic) BOOL hasProgress;
@property(nonatomic) int64_t lastCompleted;
@property(nonatomic) int64_t lastTotal;
@property(nonatomic) NSString *lastTotalText;
@property(nonatomic) NSString *lastProgressName;
@end

@implementation VeinTransfer

- (instancetype)initWithOwner:(VeinTransfers *)owner view:(WKWebView *)view download:(WKDownload *)download {
    if ((self = [super init])) {
        _owner = owner;
        _originatingView = view;
        _store = view.configuration.websiteDataStore;
        NSURLRequest *request = download.originalRequest;
        _source = Source(request.URL);
        // A retry is a new GET. Never resubmit a form, body or captured headers.
        NSString *method = request.HTTPMethod;
        if ([VeinTrust isWebURL:request.URL] &&
            vein_download_retry(method.UTF8String, [method lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
                                request.URL.user || request.URL.password)) {
            _retryURL = request.URL;
        }
        _titleText = @"";
        _detailText = _source;
        _buttonTitle = @"Cancel";
        _buttonAccessibilityLabel = [@"Cancel download from " stringByAppendingString:_source];
        _buttonHidden = NO;
        _saveAsHidden = YES;
        _state = VeinDownloading;
        [self attachDownload:download];
    }
    return self;
}

- (NSView *)ensureRowView {
    if (_row) return _row;
    _title = [NSTextField labelWithString:_titleText ?: @""];
    _title.toolTip = _titleToolTip;
    _detail = [NSTextField labelWithString:_detailText ?: @""];
    _detail.textColor = NSColor.secondaryLabelColor;
    _detail.toolTip = _detailToolTip;
    for (NSTextField *label in @[_title, _detail]) {
        label.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    }
    NSStackView *labels = [NSStackView stackViewWithViews:@[_title, _detail]];
    labels.orientation = NSUserInterfaceLayoutOrientationVertical;
    labels.alignment = NSLayoutAttributeLeading;
    labels.spacing = 2;
    _button = [NSButton buttonWithTitle:_buttonTitle ?: @"Cancel" target:self action:@selector(performAction:)];
    _button.accessibilityLabel = _buttonAccessibilityLabel;
    _button.hidden = _buttonHidden;
    _saveAs = [NSButton buttonWithTitle:@"Save As…" target:self action:@selector(saveAgain:)];
    _saveAs.accessibilityLabel = _saveAsAccessibilityLabel;
    _saveAs.hidden = _saveAsHidden;
    _row = [NSStackView stackViewWithViews:@[labels, _saveAs, _button]];
    _row.translatesAutoresizingMaskIntoConstraints = YES;
    _row.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    return _row;
}

- (void)detachRowView {
    if (_row) [_row removeFromSuperview];
}

- (NSStackView *)row {
    [self ensureRowView];
    return _row;
}

- (NSTextField *)title {
    [self ensureRowView];
    return _title;
}

- (NSTextField *)detail {
    [self ensureRowView];
    return _detail;
}

- (NSButton *)button {
    [self ensureRowView];
    return _button;
}

- (NSButton *)saveAs {
    [self ensureRowView];
    return _saveAs;
}

- (void)setTitleText:(NSString *)text {
    if (_titleText != text && ![_titleText isEqualToString:text]) {
        _titleText = text;
        if (_title) _title.stringValue = text ?: @"";
    }
}

- (void)setTitleToolTip:(NSString *)toolTip {
    _titleToolTip = toolTip;
    if (_title) _title.toolTip = toolTip;
}

- (void)setDetailText:(NSString *)text {
    if (_detailText != text && ![_detailText isEqualToString:text]) {
        _detailText = text;
        if (_detail) _detail.stringValue = text ?: @"";
    }
}

- (void)setDetailToolTip:(NSString *)toolTip {
    _detailToolTip = toolTip;
    if (_detail) _detail.toolTip = toolTip;
}

- (void)setButtonTitle:(NSString *)title {
    _buttonTitle = title;
    if (_button) _button.title = title ?: @"";
}

- (void)setButtonAccessibilityLabel:(NSString *)label {
    _buttonAccessibilityLabel = label;
    if (_button) _button.accessibilityLabel = label;
}

- (void)setButtonHidden:(BOOL)hidden {
    _buttonHidden = hidden;
    if (_button) _button.hidden = hidden;
}

- (void)setSaveAsAccessibilityLabel:(NSString *)label {
    _saveAsAccessibilityLabel = label;
    if (_saveAs) _saveAs.accessibilityLabel = label;
}

- (void)setSaveAsHidden:(BOOL)hidden {
    _saveAsHidden = hidden;
    if (_saveAs) _saveAs.hidden = hidden;
}

- (void)updateProgress {
    if (self.state != VeinDownloading || !self.download || self.received) return;
    NSProgress *progress = self.download.progress;
    int64_t completed = progress.completedUnitCount;
    int64_t total = progress.totalUnitCount;
    NSString *name = self.destination.lastPathComponent ?: self.suggestion ?: @"File";
    if (self.hasProgress && completed == self.lastCompleted && total == self.lastTotal &&
        (name == self.lastProgressName || [name isEqualToString:self.lastProgressName])) {
        return;
    }
    NSByteCountFormatter *formatter = self.owner.byteFormatter;
    NSString *completedText = formatter
        ? [formatter stringFromByteCount:completed]
        : [NSByteCountFormatter stringFromByteCount:completed countStyle:NSByteCountFormatterCountStyleFile];
    NSString *amount = completedText;
    if (total > 0) {
        if (!self.hasProgress || total != self.lastTotal || !self.lastTotalText) {
            self.lastTotalText = formatter
                ? [formatter stringFromByteCount:total]
                : [NSByteCountFormatter stringFromByteCount:total countStyle:NSByteCountFormatterCountStyleFile];
        }
        amount = [completedText stringByAppendingFormat:@" of %@", self.lastTotalText];
    } else {
        self.lastTotalText = nil;
    }
    self.hasProgress = YES;
    self.lastCompleted = completed;
    self.lastTotal = total;
    self.lastProgressName = name;
    self.titleText = [NSString stringWithFormat:@"%@ — Downloading %@", name, amount];
}

- (void)attachDownload:(WKDownload *)download {
    self.download = download;
    self.received = NO;
    self.hasProgress = NO;
    self.lastCompleted = 0;
    self.lastTotal = 0;
    self.lastTotalText = nil;
    self.lastProgressName = nil;
    download.delegate = self;
    [self updateProgress];
    [self.owner transferDidStartProgress:self];
}

- (void)end:(VeinTransferState)state reason:(NSString *)reason {
    if (vein_transfer_state(self.state, state) != state || self.state == state) return;
    self.state = state;
    [self.owner transferDidStopProgress:self];
    self.download.delegate = nil;
    self.download = nil;
    dispatch_block_t resume = self.deferredDestination;
    self.deferredDestination = nil;
    if (resume) resume();
    self.retryView = nil;
    DiscardStaging(self.stagingDirectory);
    DiscardStaging(self.incomingDirectory);
    self.stagingDirectory = nil;
    self.incomingDirectory = nil;
    self.saveAsHidden = YES;
    NSString *name = self.destination.lastPathComponent ?: self.suggestion ?: @"File";
    NSString *title = [NSString stringWithFormat:@"%@ — %@", name, reason];
    self.titleText = title;
    self.titleToolTip = title;
    self.buttonHidden = state == VeinCancelled || (state == VeinFailed && !self.retryURL);
    self.buttonTitle = state == VeinCompleted ? @"Show in Finder" : @"Retry";
    self.buttonAccessibilityLabel = [NSString stringWithFormat:@"%@ %@", self.buttonTitle, name];
    if (state != VeinFailed || !self.retryURL) {
        self.store = nil;
        self.retryURL = nil;
    }
}

- (void)cancel {
    if (self.state != VeinDownloading) return;
    WKDownload *download = self.download;
    self.copyCancelled = YES;
    [self end:VeinCancelled reason:@"Cancelled"];
    if (!self.received) [download cancel:nil];
}

- (void)performAction:(id)sender {
    if (self.state == VeinDownloading) {
        [self cancel];
    } else if (self.state == VeinCompleted) {
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[self.destination]];
    } else if (self.state == VeinFailed && self.retryURL) {
        // A different tab may have a different nonpersistent data store.
        // Use the original store without retaining the closed tab or its page.
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = self.store;
        self.retryView = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:config];
        self.state = vein_transfer_state(self.state, VeinDownloading);
        self.buttonTitle = @"Cancel";
        self.buttonAccessibilityLabel = [@"Cancel " stringByAppendingString:self.suggestion ?: self.source];
        self.titleText = @"Retrying…";
        self.titleToolTip = nil;
        self.destination = nil;
        self.detailText = Source(self.retryURL);
        self.detailToolTip = nil;
        [self.retryView startDownloadUsingRequest:[NSURLRequest requestWithURL:self.retryURL]
                      completionHandler:^(WKDownload *download) {
            if (self.state == VeinDownloading) [self attachDownload:download];
            else [download cancel:nil];
        }];
    }
}

- (void)download:(WKDownload *)download willPerformHTTPRedirection:(NSHTTPURLResponse *)response
      newRequest:(NSURLRequest *)request decisionHandler:(void (^)(WKDownloadRedirectPolicy))decision {
    BOOL allow = download == self.download && [VeinTrust isWebURL:request.URL];
    decision(allow ? WKDownloadRedirectPolicyAllow : WKDownloadRedirectPolicyCancel);
    if (!allow && download == self.download) [self end:VeinFailed reason:@"Failed — blocked redirect"];
}

// Refuse an unsupported volume before accepting any bytes. A check-then-
// rename fallback could replace a file created during the transfer.
- (BOOL)supportsExclusiveRename:(NSURL *)folder {
    NSNumber *supported;
    return [folder getResourceValue:&supported forKey:NSURLVolumeSupportsExclusiveRenamingKey error:nil]
        && supported.boolValue;
}

// After WebKit finishes, a save error needs another location, not another
// network request. Keep Cancel available to discard the staged file.
- (void)saveFailed:(NSString *)reason {
    if (!self.received) {
        [self end:VeinFailed reason:reason];
        return;
    }
    NSString *name = self.destination.lastPathComponent;
    NSString *title = [NSString stringWithFormat:@"%@ — %@", name, reason];
    self.titleText = title;
    self.titleToolTip = title;
    self.saveAsAccessibilityLabel = [NSString stringWithFormat:@"Save %@ as…", name];
    self.saveAsHidden = NO;
}

- (void)selectDestination:(NSString *)name forDownload:(WKDownload *)download
               completion:(void (^)(BOOL))completion {
    if (self.owner.confirmingClose) {
        __weak VeinTransfer *item = self;
        self.deferredDestination = ^{
            if (download != item.download) completion(NO);
            else [item selectDestination:name forDownload:download completion:completion];
        };
        return;
    }
    if (!self.owner.browser || self.owner.picker || self.owner.browser.window.attachedSheet) {
        [self saveFailed:@"Failed — save dialog unavailable"];
        completion(NO);
        return;
    }
    [self.owner chooseDestinationForName:name source:self.source completion:^(NSURL *url) {
        if (download != self.download) {
            completion(NO);
            return;
        }
        if (!url) {
            if (self.received) [self saveFailed:@"Not saved"];
            else [self end:VeinCancelled reason:@"Cancelled"];
            completion(NO);
            return;
        }
        self.destination = url;
        self.approvedVersion = FileVersion(url);
        self.buttonAccessibilityLabel = [@"Cancel " stringByAppendingString:url.lastPathComponent];
        NSString *detail = [NSString stringWithFormat:@"%@ → %@", self.source, url.path];
        self.detailText = detail;
        self.detailToolTip = detail;
        struct stat st;
        if (!url.isFileURL || ![self supportsExclusiveRename:url.URLByDeletingLastPathComponent] ||
            (!self.approvedVersion && lstat(url.fileSystemRepresentation, &st) == 0)) {
            [self saveFailed:@"Failed — this location does not support safe saves"];
            completion(NO);
            return;
        }
        [self updateProgress];
        completion(YES);
    }];
}

- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response
        suggestedFilename:(NSString *)name completionHandler:(void (^)(NSURL *))completion {
    if (download != self.download) {
        completion(nil);
        return;
    }
    if (![VeinTrust isWebURL:response.URL] || ![response isKindOfClass:NSHTTPURLResponse.class] ||
        !vein_download_response(((NSHTTPURLResponse *)response).statusCode, false, NULL, 0)) {
        [self end:VeinFailed reason:@"Failed — invalid download response"];
        completion(nil);
        return;
    }
    self.source = Source(response.URL);
    self.detailText = self.source;
    if (!vein_safe_download_name(name.UTF8String, [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding])) {
        name = @"Download";
    }
    self.suggestion = name;
    if (!self.retryView && ![self.owner canOfferDownload:download from:self.originatingView]) {
        [self end:VeinFailed reason:self.retryURL ? @"Not started — choose Retry to save" : @"Not started — request again in the active tab"];
        completion(nil);
        return;
    }
    [self selectDestination:name forDownload:download completion:^(BOOL accepted) {
        if (!accepted) {
            completion(nil);
            return;
        }
        // WebKit requires a nonexistent path. Stage on the chosen volume so
        // interrupted downloads leave the old file intact.
        NSURL *directory = StagingDirectory(self.destination);
        if (!directory) {
            [self end:VeinFailed reason:@"Failed — cannot write to folder"];
            completion(nil);
            return;
        }
        self.stagingDirectory = directory;
        completion(Payload(directory));
    }];
}

- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)data {
    if (download == self.download) [self end:VeinFailed reason:[@"Failed — " stringByAppendingString:error.localizedDescription]];
}

- (void)downloadDidFinish:(WKDownload *)download {
    if (download != self.download) return;
    self.received = YES;
    [self.owner transferDidStopProgress:self];
    [self publish];
}

- (void)saveAgain:(id)sender {
    self.saveAsHidden = YES;
    [self selectDestination:self.destination.lastPathComponent forDownload:self.download completion:^(BOOL accepted) {
        if (accepted) [self publish];
    }];
}

// A replacement name may point to another volume. Keep the original until
// a private copy is complete, then publish atomically on that volume.
- (void)copyToDestinationVolume {
    NSURL *directory = StagingDirectory(self.destination);
    if (!directory) {
        [self saveFailed:@"Failed — cannot write to folder"];
        return;
    }
    // Create the file before handing off to the worker. Cancel and Quit can
    // now unlink both paths immediately and the worker cannot recreate them.
    NSURL *original = self.stagingDirectory;
    int source = open(Payload(original).fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    int target = open(Payload(directory).fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (source < 0 || target < 0) {
        if (source >= 0) close(source);
        if (target >= 0) close(target);
        DiscardStaging(directory);
        [self saveFailed:@"Failed — cannot copy file"];
        return;
    }
    self.incomingDirectory = directory;
    self.titleText = @"Saving…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        copyfile_state_t state = copyfile_state_alloc();
        BOOL copied = state && !self.copyCancelled &&
            copyfile_state_set(state, COPYFILE_STATE_STATUS_CTX, (__bridge void *)self) == 0 &&
            copyfile_state_set(state, COPYFILE_STATE_STATUS_CB, CopyProgress) == 0 &&
            fcopyfile(source, target, state, COPYFILE_DATA | COPYFILE_XATTR | COPYFILE_STAT) == 0;
        if (state) copyfile_state_free(state);
        close(source);
        if (close(target) != 0) copied = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.incomingDirectory != directory) return; // cancelled
            self.incomingDirectory = nil;
            if (!copied) {
                DiscardStaging(directory);
                [self saveFailed:@"Failed — cannot copy file"];
                return;
            }
            self.stagingDirectory = directory;
            DiscardStaging(original);
            [self publish];
        });
    });
}

- (int)movePayloadReplacing:(BOOL)replace {
    return renamex_np(Payload(self.stagingDirectory).fileSystemRepresentation,
                      self.destination.fileSystemRepresentation, replace ? 0 : RENAME_EXCL) == 0 ? 0 : errno;
}

- (void)publish {
    int error = [self movePayloadReplacing:NO];
    if (error == EEXIST) {
        if (![self.approvedVersion isEqual:FileVersion(self.destination)]) {
            // A new or changed file needs fresh consent.
            self.titleText = @"Destination changed — choose where to save";
            [self saveAgain:nil];
            return;
        }
        error = [self movePayloadReplacing:YES];
    }
    // Either rename attempt may be the first to report a volume crossing.
    if (!error) {
        [self end:VeinCompleted reason:@"Completed"];
    } else if (error == EXDEV && ![self.stagingDirectory.URLByDeletingLastPathComponent.path
                                       isEqual:self.destination.URLByDeletingLastPathComponent.path]) {
        [self copyToDestinationVolume];
    } else {
        [self saveFailed:@"Failed — cannot save file"];
    }
}
@end
