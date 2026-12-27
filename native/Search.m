#import "Search.h"
#import "Profile.h"

extern uint64_t vein_search_url(const void *, size_t, const void *, size_t, void *, size_t);

NSNotificationName const VeinSearchProviderDidChangeNotification =
    @"VeinSearchProviderDidChangeNotification";
static NSString *const ProviderKey = @"search.provider";

// Navigation restores the page URL when editing ends. Keep a rejected
// question only for the keyboard trip from the field to the picker.
@interface VeinProviderPicker : NSPopUpButton
@property(nonatomic, copy) NSString *draft;
@end

@implementation VeinProviderPicker
- (BOOL)resignFirstResponder {
    if (![super resignFirstResponder]) return NO;
    self.draft = nil;
    return YES;
}
@end

@interface VeinSearch ()
@property(nonatomic, weak) NSTextField *addressField;
@property(nonatomic) VeinProviderPicker *picker;
@property(nonatomic) NSTextField *message;
@end

@implementation VeinSearch
VEIN_FEATURE(VeinSearch)

+ (NSArray<NSString *> *)providerIdentifiers {
    return @[@"google", @"duckduckgo", @"off"];
}

+ (NSString *)titleForProviderIdentifier:(NSString *)identifier {
    return @{@"google": @"Google", @"duckduckgo": @"DuckDuckGo", @"off": @"Search Off"}[identifier];
}

+ (NSError *)invalidProviderError {
    return [NSError errorWithDomain:@"org.gordysc.vein.search" code:1
                           userInfo:@{NSLocalizedDescriptionKey: @"Unknown search provider."}];
}

+ (NSString *)providerIdentifierWithError:(NSError **)error {
    NSError *failure = nil;
    id value = [VeinProfile objectForKey:ProviderKey error:&failure];
    if (!failure) {
        if (!value) return @"google";
        if ([[self providerIdentifiers] containsObject:value]) return value;
    }
    if (error) *error = failure ?: [self invalidProviderError];
    return @"off";
}

+ (NSString *)providerIdentifier {
    return [self providerIdentifierWithError:NULL];
}

+ (BOOL)setProviderIdentifier:(NSString *)identifier error:(NSError **)error {
    if (![[self providerIdentifiers] containsObject:identifier]) {
        if (error) *error = [self invalidProviderError];
        return NO;
    }
    if (![VeinProfile setObject:identifier forKey:ProviderKey error:error]) return NO;
    [NSNotificationCenter.defaultCenter postNotificationName:VeinSearchProviderDidChangeNotification
                                                     object:nil];
    return YES;
}

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if (!(self = [super init])) return nil;
    _addressField = browser.addressField;
    _picker = [[VeinProviderPicker alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _picker.accessibilityLabel = @"Web search provider";
    _picker.toolTip = @"Choose where to send searches when you press Return, or turn search off.";
    for (NSString *identifier in VeinSearch.providerIdentifiers) {
        [_picker addItemWithTitle:[VeinSearch titleForProviderIdentifier:identifier]];
        _picker.lastItem.representedObject = identifier;
    }
    _picker.target = self;
    _picker.action = @selector(chooseProvider:);
    [browser.trailingControls addArrangedSubview:_picker];

    _message = [NSTextField wrappingLabelWithString:@""];
    _message.hidden = YES;
    [browser.topRows addArrangedSubview:_message];

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(refreshProvider:)
                   name:VeinSearchProviderDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(clearMessage:)
                   name:NSControlTextDidChangeNotification object:browser.addressField];
    [center addObserver:self selector:@selector(editingEnded:)
                   name:NSControlTextDidEndEditingNotification object:browser.addressField];
    [self refreshProvider:nil];
    return self;
}

- (void)clearMessage:(NSNotification *)notification {
    self.message.hidden = YES;
}

- (void)editingEnded:(NSNotification *)notification {
    if (self.message.hidden) return;
    self.message.hidden = YES;
    if ([notification.userInfo[@"NSTextMovement"] integerValue] == NSTextMovementCancel) return;
    self.picker.draft = self.addressField.stringValue;
    // AppKit finishes transferring first responder after this notification.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.picker.window.firstResponder != self.picker) self.picker.draft = nil;
    });
}

- (void)didShowWebView:(WKWebView *)view {
    self.picker.draft = nil;
    self.message.hidden = YES;
}

- (void)showMessage:(NSString *)text {
    self.message.stringValue = text;
    self.message.hidden = NO;
    NSAccessibilityPostNotificationWithUserInfo(NSApp, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey: text, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityMedium)});
}

- (void)refreshProvider:(NSNotification *)notification {
    NSString *identifier = VeinSearch.providerIdentifier;
    [self.picker selectItemAtIndex:[self.picker indexOfItemWithRepresentedObject:identifier]];
    self.addressField.placeholderString = [identifier isEqual:@"off"] ? @"Enter an address" :
        [NSString stringWithFormat:@"Search %@ or enter an address", self.picker.title];
    self.message.hidden = YES;
}

- (void)chooseProvider:(NSPopUpButton *)sender {
    if (self.picker.draft && sender.window.firstResponder == sender) {
        self.addressField.stringValue = self.picker.draft;
        [self.addressField.window makeFirstResponder:self.addressField];
        // Programmatic changes don't tell navigation that editing resumed.
        [(NSTextView *)self.addressField.currentEditor didChangeText];
    }
    if (![VeinSearch setProviderIdentifier:sender.selectedItem.representedObject error:NULL]) {
        [self refreshProvider:nil];
        [self showMessage:@"Couldn’t save the search provider. Check the selection before searching."];
    }
}

- (void)showInvalidAddressMessage {
    [self showMessage:@"Vein can’t open this as a web address. Edit it and try again."];
}

- (NSURL *)searchURLForTerms:(NSString *)terms {
    // A stale picker must never authorize a different destination.
    NSString *provider = VeinSearch.providerIdentifier;
    if (![provider isEqual:self.picker.selectedItem.representedObject]) {
        [self refreshProvider:nil];
        [self showMessage:@"Search settings changed. Check the selected provider and try again."];
        return nil;
    }
    if ([provider isEqualToString:@"off"]) {
        [self showMessage:@"Web search is off. Enter a web address or choose a search provider."];
        return nil;
    }

    NSData *query = [terms dataUsingEncoding:NSUTF8StringEncoding];
    // Each UTF-8 byte expands to at most %XX, plus the fixed endpoint.
    NSMutableData *output = [NSMutableData dataWithLength:64 + 3 * query.length];
    NSData *identifier = [provider dataUsingEncoding:NSUTF8StringEncoding];
    NSUInteger count = vein_search_url(identifier.bytes, identifier.length, query.bytes, query.length,
                                       output.mutableBytes, output.length);
    if (count) {
        NSString *url = [[NSString alloc] initWithBytes:output.bytes length:count encoding:NSUTF8StringEncoding];
        return [NSURL URLWithString:url];
    }
    [self showMessage:@"Couldn’t create a search. Edit the text and try again."];
    return nil;
}
@end
