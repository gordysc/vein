#import "AddressMatches.h"
#import "Bookmarks.h"
#import "History.h"
#import "Navigation.h"
#import "Profile.h"

NSNotificationName const VeinAddressMatchesPreferenceDidChangeNotification = @"VeinAddressMatchesPreferenceDidChange";
static NSString *const Preference = @"address.localMatches";
enum { MatchLimit = 5 };

// Bound both visible labels and announcements without splitting a glyph.
// The button always retains the complete destination for submission.
static NSString *Excerpt(NSString *value, NSUInteger limit) {
    if (value.length <= limit) return value;
    NSUInteger end = [value rangeOfComposedCharacterSequenceAtIndex:limit].location;
    return [[value substringToIndex:end] stringByAppendingString:@"…"];
}

// Overlay the page without resizing it on every edit. Keep the field editor
// as first responder, including during a click on a result.
@interface VeinMatchList : NSStackView @end
@implementation VeinMatchList
- (void)drawRect:(NSRect)dirtyRect {
    [NSColor.windowBackgroundColor setFill];
    NSRectFill(self.bounds);
    [super drawRect:dirtyRect];
}
@end

@interface VeinMatchButton : NSButton
@property(nonatomic) NSURL *destination;
@end

@implementation VeinMatchButton
- (BOOL)acceptsFirstResponder { return NO; }
- (void)drawRect:(NSRect)dirtyRect {
    if (self.state == NSControlStateValueOn) {
        [NSColor.selectedContentBackgroundColor setFill];
        NSRectFill(self.bounds);
    }
    [super drawRect:dirtyRect];
}
@end

@interface VeinAddressMatches ()
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) BOOL enabled;
@property(nonatomic) VeinMatchList *list;
@property(nonatomic) VeinMatchButton *selected;
@property(nonatomic, copy) NSString *query;
@end

@implementation VeinAddressMatches
VEIN_FEATURE(VeinAddressMatches)

+ (BOOL)enabled {
    id value = [VeinProfile objectForKey:Preference error:NULL];
    return value && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() && [value boolValue];
}

+ (BOOL)setEnabled:(BOOL)enabled {
    if (![VeinProfile setObject:@(enabled) forKey:Preference error:NULL]) return NO;
    [NSNotificationCenter.defaultCenter postNotificationName:VeinAddressMatchesPreferenceDidChangeNotification
                                                     object:nil];
    return YES;
}

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if (!(self = [super init])) return nil;
    _browser = browser;
    if (browser.privateBrowsing) return self;
    _enabled = VeinAddressMatches.enabled;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(preferenceChanged:)
                   name:VeinAddressMatchesPreferenceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(sourceChanged:) name:VeinHistoryDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(sourceChanged:) name:VeinBookmarksDidReloadNotification object:nil];
    [center addObserver:self selector:@selector(edited:) name:NSControlTextDidChangeNotification object:browser.addressField];
    [center addObserver:self selector:@selector(endEditing:) name:NSControlTextDidEndEditingNotification object:browser.addressField];
    [center addObserver:self selector:@selector(endEditing:) name:NSWindowWillBeginSheetNotification object:browser.window];
    return self;
}

- (void)dismiss {
    if (!self.list) return;
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSTextStorageDidProcessEditingNotification object:nil];
    [self.list removeFromSuperview];
    self.list = nil;
    self.selected = nil;
    self.query = nil;
}

// An input method can replace characters without notifying the control
// until it commits. Remove stale rows before waiting for the next edit.
- (void)storageChanged:(NSNotification *)note {
    NSTextStorage *storage = note.object;
    if (storage.editedMask & NSTextStorageEditedCharacters) [self dismiss];
}

- (void)endEditing:(NSNotification *)note { [self dismiss]; }
- (void)willHideWebView:(WKWebView *)view { [self dismiss]; }
- (void)willPerformNavigationCommand { [self dismiss]; }

- (void)windowWillClose {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self dismiss];
}

- (void)preferenceChanged:(NSNotification *)note {
    self.enabled = VeinAddressMatches.enabled;
    if (!self.enabled) [self dismiss];
}

- (void)sourceChanged:(NSNotification *)note {
    if (!self.list) return;
    if (note.object && note.object != [self.browser featureOfClass:VeinBookmarks.class]) return;
    NSURL *selected = self.selected.destination;
    [self refreshSelecting:selected];
    if (selected && !self.selected) [self highlight:nil announce:YES];
}

- (void)edited:(NSNotification *)note {
    if (self.enabled) [self refreshSelecting:nil];
}

- (void)refreshSelecting:(NSURL *)selection {
    [self dismiss];
    NSTextField *field = self.browser.addressField;
    NSTextView *editor = (NSTextView *)field.currentEditor;
    NSString *query = [editor.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!query.length || editor.hasMarkedText || field.window.attachedSheet) return;

    NSMutableArray<VeinMatchButton *> *rows = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    // A new bookmark or visit must not push a highlighted destination
    // below the limit and turn Return into an unintended web search.
    BOOL (^needsMore)(void) = ^BOOL{
        return rows.count < MatchLimit || (selection && ![seen containsObject:selection.absoluteString]);
    };
    BOOL (^add)(NSString *, NSString *, NSURL *) = ^BOOL(NSString *source, NSString *title, NSURL *url) {
        if ([seen containsObject:url.absoluteString]) return YES;
        if (rows.count == MatchLimit) {
            if (![url isEqual:selection]) return YES;
            [rows removeLastObject];
        }
        [seen addObject:url.absoluteString];
        // Keep page-supplied text on one line and isolate its direction
        // so a title cannot hide or reorder the destination that follows.
        NSString *name = Excerpt(title, 32);
        name = [name stringByReplacingOccurrencesOfString:@"[\\p{Bidi_Control}\\p{Cc}\\p{Zl}\\p{Zp}]"
            withString:@" " options:NSRegularExpressionSearch range:NSMakeRange(0, name.length)];
        NSString *label = [NSString stringWithFormat:@"%@   \u2068%@\u2069   —   %@", source,
            name, Excerpt(url.absoluteString, 160)];
        VeinMatchButton *row = [VeinMatchButton buttonWithTitle:label target:self action:@selector(open:)];
        row.destination = url;
        row.accessibilityLabel = label;
        row.alignment = NSTextAlignmentLeft;
        row.bordered = NO;
        row.lineBreakMode = NSLineBreakByTruncatingTail;
        [row setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [row.heightAnchor constraintEqualToConstant:28].active = YES;
        [rows addObject:row];
        return needsMore();
    };
    VeinBookmarks *bookmarks = [self.browser featureOfClass:VeinBookmarks.class];
    [bookmarks enumerateMatchesForQuery:query usingBlock:^BOOL(NSString *title, NSURL *url) {
        return add(@"Bookmark", title, url);
    }];
    if (needsMore()) {
        [VeinHistory enumerateMatchesForQuery:query usingBlock:^BOOL(NSString *title, NSURL *url) {
            return add(@"History", title, url);
        }];
    }
    if (!rows.count) return;

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(storageChanged:)
        name:NSTextStorageDidProcessEditingNotification object:editor.textStorage];
    self.query = editor.string;
    VeinMatchList *list = [VeinMatchList stackViewWithViews:rows];
    self.list = list;
    list.accessibilityRole = NSAccessibilityGroupRole;
    list.accessibilityLabel = @"Local address matches";
    list.orientation = NSUserInterfaceLayoutOrientationVertical;
    list.spacing = 1;
    list.edgeInsets = NSEdgeInsetsMake(4, 12, 6, 12);
    list.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = field.window.contentView;
    [content addSubview:list];
    [NSLayoutConstraint activateConstraints:@[
        [list.topAnchor constraintEqualToAnchor:field.bottomAnchor constant:4],
        [list.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
    ]];
    for (VeinMatchButton *row in rows) {
        [row.widthAnchor constraintEqualToAnchor:list.widthAnchor constant:-24].active = YES;
        if ([row.destination isEqual:selection]) [self highlight:row announce:NO];
    }
}

- (void)highlight:(VeinMatchButton *)row announce:(BOOL)announce {
    self.selected.state = NSControlStateValueOff;
    self.selected.contentTintColor = nil;
    self.selected = row;
    row.state = NSControlStateValueOn;
    row.contentTintColor = NSColor.alternateSelectedControlTextColor;
    if (announce && self.browser.window.isKeyWindow) {
        NSAccessibilityPostNotificationWithUserInfo(NSApp, NSAccessibilityAnnouncementRequestedNotification,
            @{NSAccessibilityAnnouncementKey: row.accessibilityLabel ?: @"No match selected",
              NSAccessibilityPriorityKey: @(NSAccessibilityPriorityMedium)});
    }
}

- (void)open:(VeinMatchButton *)row {
    NSTextView *editor = (NSTextView *)self.browser.addressField.currentEditor;
    if (![self.list.arrangedSubviews containsObject:row] || editor.hasMarkedText ||
        ![self.query isEqual:editor.string]) return;
    NSURL *url = row.destination;
    [self.browser prepareForNavigationCommand];
    VeinNavigation *navigation = [self.browser featureOfClass:VeinNavigation.class];
    if ([navigation submitURL:url]) [self.browser.window makeFirstResponder:self.browser.webView];
}

- (BOOL)handleCommand:(SEL)command {
    if (!self.list) return NO;
    if (command == @selector(cancelOperation:)) {
        [self dismiss];
    } else if (command == @selector(insertNewline:) && self.selected) {
        [self open:self.selected];
    } else if (command == @selector(moveDown:) || command == @selector(moveUp:)) {
        NSArray *rows = self.list.arrangedSubviews;
        NSInteger index = self.selected ? (NSInteger)[rows indexOfObject:self.selected] : -1;
        if (command == @selector(moveDown:)) index = MIN(index + 1, (NSInteger)rows.count - 1);
        else index = index < 0 ? (NSInteger)rows.count - 1 : index - 1;
        [self highlight:index < 0 ? nil : rows[index] announce:YES];
    } else {
        return NO;
    }
    return YES;
}
@end
