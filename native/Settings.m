#import "Settings.h"
#import "AddressMatches.h"
#import "ClearData.h"
#import "Menus.h"
#import "Permissions.h"
#import "Search.h"
#import "Session.h"

extern uint8_t vein_settings_defaults(uint8_t restore, const char *provider, size_t length);

static NSString *const DefaultsHelp = @"Restore Defaults selects Google, starts fresh and turns off local matches. It keeps permissions, browsing records and files.";

enum { FreshStart = 1, GoogleSearch = 2 };
enum { OpenPermissions = 10, OpenClearData };

// Keep every control reachable with Tab even when macOS Keyboard
// Navigation is off. Disabled buttons stay out of the loop.
@interface VeinSettingsButton : NSButton @end
@implementation VeinSettingsButton
- (BOOL)acceptsFirstResponder { return self.enabled; }
- (BOOL)canBecomeKeyView { return self.enabled; }
@end

@interface VeinSettingsPicker : NSPopUpButton @end
@implementation VeinSettingsPicker
- (BOOL)acceptsFirstResponder { return self.enabled; }
- (BOOL)canBecomeKeyView { return self.enabled; }
@end

@interface VeinSettingsPanel : NSPanel @end
@implementation VeinSettingsPanel
// Consume Close before the browser's explicit Close Tab menu target.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSEventModifierFlags modifiers = event.modifierFlags & (NSEventModifierFlagCommand |
        NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift);
    // Some layouts switch to QWERTY while Command is held.
    NSString *key = event.characters.length ? event.characters : event.charactersIgnoringModifiers;
    if (modifiers == NSEventModifierFlagCommand && [key.lowercaseString isEqual:@"w"]) {
        [self cancelOperation:nil];
        return YES;
    }
    return [super performKeyEquivalent:event];
}

// Handle navigation keys that non-text controls pass up the responder chain.
- (void)keyDown:(NSEvent *)event {
    NSString *key = event.charactersIgnoringModifiers;
    if (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl)) {
        [super keyDown:event];
    } else if ([key isEqual:@"\t"] || [key isEqual:@"\031"]) {
        if (event.modifierFlags & NSEventModifierFlagShift) [self selectPreviousKeyView:nil];
        else [self selectNextKeyView:nil];
    } else if ([key isEqual:@" "] && [self.firstResponder isKindOfClass:NSButton.class]) {
        if (!event.isARepeat) [(NSButton *)self.firstResponder performClick:nil];
    } else if ([key isEqual:@"\r"]) {
        [self.sheetParent endSheet:self returnCode:NSModalResponseOK];
    } else if ([key isEqual:@"\033"]) {
        [self cancelOperation:nil];
    } else {
        [super keyDown:event];
    }
}

- (void)cancelOperation:(id)sender {
    [self.sheetParent endSheet:self returnCode:NSModalResponseCancel];
}
@end

@interface VeinSettings () <NSMenuItemValidation>
@property(nonatomic, weak) VeinBrowser *browser;
@property(nonatomic) NSPanel *panel;
@property(nonatomic) NSButton *startup;
@property(nonatomic) NSPopUpButton *search;
@property(nonatomic) NSButton *matches;
@property(nonatomic) NSButton *defaults;
@property(nonatomic) NSTextField *status;
@end

@implementation VeinSettings
VEIN_FEATURE(VeinSettings)

- (instancetype)initWithBrowser:(VeinBrowser *)browser {
    if (!(self = [super init])) return nil;
    _browser = browser;
    NSMenu *menu = VeinMenu(browser, @"Vein");
    NSMenuItem *about = [menu insertItemWithTitle:@"About Vein" action:@selector(showAbout:)
                                    keyEquivalent:@"" atIndex:0];
    about.target = self;
    [menu insertItem:NSMenuItem.separatorItem atIndex:1];
    NSMenuItem *settings = [menu insertItemWithTitle:@"Settings…" action:@selector(showSettings:)
                                       keyEquivalent:@"," atIndex:2];
    settings.target = self;
    settings.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [menu insertItem:NSMenuItem.separatorItem atIndex:3];

    for (NSNotificationName name in @[VeinAddressMatchesPreferenceDidChangeNotification,
                                      VeinSearchProviderDidChangeNotification,
                                      VeinStartupPreferenceDidChangeNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(preferenceChanged:)
                                                  name:name object:nil];
    }
    return self;
}

- (BOOL)canPresentSheet {
    NSWindow *window = self.browser.window;
    return window && !window.miniaturized && !window.attachedSheet;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return self.canPresentSheet;
}

- (void)showAbout:(id)sender {
    if (!self.canPresentSheet) return;
    NSBundle *app = NSBundle.mainBundle;
    NSBundle *engine = [NSBundle bundleForClass:WKWebView.class];
    NSAlert *about = [NSAlert new];
    about.messageText = @"About Vein";
    about.informativeText = [NSString stringWithFormat:@"Vein %@ (build %@)\nWebKit %@",
        [app objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
        [app objectForInfoDictionaryKey:@"CFBundleVersion"],
        [engine objectForInfoDictionaryKey:@"CFBundleVersion"]];
    [about beginSheetModalForWindow:self.browser.window completionHandler:nil];
}

static NSTextField *Heading(NSString *title) {
    NSTextField *label = [NSTextField labelWithString:title];
    label.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    return label;
}

static NSTextField *Hint(NSString *text) {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    label.textColor = NSColor.secondaryLabelColor;
    label.preferredMaxLayoutWidth = 420;
    [label.widthAnchor constraintEqualToConstant:420].active = YES;
    return label;
}

- (void)buildPanel {
    self.startup = [VeinSettingsButton checkboxWithTitle:@"Reopen previous tabs at startup"
                                        target:self action:@selector(changeStartup:)];
    self.search = [[VeinSettingsPicker alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.search.accessibilityLabel = @"Search provider";
    self.search.target = self;
    self.search.action = @selector(changeSearch:);
    for (NSString *provider in VeinSearch.providerIdentifiers) {
        [self.search addItemWithTitle:[VeinSearch titleForProviderIdentifier:provider]];
        self.search.lastItem.representedObject = provider;
    }

    self.matches = [VeinSettingsButton checkboxWithTitle:@"Show local address matches"
                                        target:self action:@selector(changeMatches:)];
    self.matches.enabled = !self.browser.privateBrowsing;
    NSTextField *matchesHint = Hint(@"Match bookmarks and history on this Mac, even with Search Off. Available only in regular windows.");

    NSButton *permissions = [VeinSettingsButton buttonWithTitle:@"Site Permissions…" target:self action:@selector(finish:)];
    permissions.tag = OpenPermissions;
    NSButton *clear = [VeinSettingsButton buttonWithTitle:@"Clear Browsing Data…" target:self action:@selector(finish:)];
    clear.tag = OpenClearData;
    BOOL persistent = !self.browser.privateBrowsing && self.browser.webView.configuration.websiteDataStore.isPersistent;
    permissions.enabled = clear.enabled = persistent;

    self.defaults = [VeinSettingsButton buttonWithTitle:@"Restore Defaults" target:self action:@selector(restoreDefaults:)];
    self.defaults.toolTip = DefaultsHelp;
    self.defaults.accessibilityHelp = DefaultsHelp;
    NSButton *done = [VeinSettingsButton buttonWithTitle:@"Done" target:self action:@selector(finish:)];
    done.keyEquivalent = @"\r";
    self.status = Hint(@"");
    [self.status.heightAnchor constraintGreaterThanOrEqualToConstant:30].active = YES;

    NSTextField *title = Heading(@"Settings");
    title.font = [NSFont boldSystemFontOfSize:18];
    NSTextField *startupHint = Hint(@"On the next launch, reopen regular tabs instead of starting fresh. If Vein quit unexpectedly, it asks first.");
    NSTextField *searchHint = Hint(@"Applies to the next search in every window. Vein sends terms only when you submit them. Choose Search Off for addresses only.");
    NSString *privacy = @"Review saved camera and microphone decisions or choose which browsing records and site data to remove.";
    if (self.browser.privateBrowsing) {
        privacy = @"Preferences are shared. Open a regular window to manage saved permissions and browsing data.";
    } else if (!persistent) {
        privacy = @"Saved permissions and browsing data are unavailable while Vein is using a temporary profile.";
    }
    NSTextField *privacyHint = Hint(privacy);
    NSStackView *buttons = [NSStackView stackViewWithViews:@[self.defaults, [NSView new], done]];
    NSStackView *stack = [NSStackView stackViewWithViews:@[
        title, self.startup, startupHint,
        [NSStackView stackViewWithViews:@[Heading(@"Search provider"), self.search]], searchHint,
        self.matches, matchesHint,
        Heading(@"Privacy"), [NSStackView stackViewWithViews:@[permissions, clear]], privacyHint,
        self.status, buttons
    ]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    [buttons.widthAnchor constraintEqualToAnchor:self.status.widthAnchor].active = YES;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 6;
    stack.edgeInsets = NSEdgeInsetsMake(20, 24, 20, 24);
    for (NSView *view in @[title, startupHint, matchesHint, privacyHint]) {
        [stack setCustomSpacing:16 afterView:view];
    }
    self.panel = [[VeinSettingsPanel alloc] initWithContentRect:NSMakeRect(0, 0, 468, stack.fittingSize.height)
                                            styleMask:NSWindowStyleMaskTitled
                                              backing:NSBackingStoreBuffered defer:NO];
    self.panel.title = @"Settings";
    self.panel.preventsApplicationTerminationWhenModal = NO;
    self.panel.hidesOnDeactivate = NO;
    self.panel.contentView = stack;
    self.panel.initialFirstResponder = self.startup;
    [self.panel recalculateKeyViewLoop];
}

- (void)showSettings:(id)sender {
    if (!self.canPresentSheet) return;
    NSWindow *window = self.browser.window;
    if (!self.panel) [self buildPanel];
    dispatch_block_t restoreFocus = VeinCaptureFocus(self.browser);
    [window beginSheet:self.panel completionHandler:^(NSModalResponse result) {
        // AppKit still reports Settings as the attached sheet in this callback.
        // Wait until it detaches before restoring focus or presenting another.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!window.isVisible || window.attachedSheet) return;
            restoreFocus();
            if (result == OpenPermissions) {
                VeinPermissions *permissions = [self.browser featureOfClass:VeinPermissions.class];
                [permissions showPermissions:nil];
            } else if (result == OpenClearData) {
                VeinClearData *clear = [self.browser featureOfClass:VeinClearData.class];
                [clear showClearData:nil];
            }
        });
    }];
    [self refresh:nil];
    [self.panel makeFirstResponder:self.startup];
}

- (void)finish:(NSButton *)button {
    [self.browser.window endSheet:self.panel returnCode:button.tag];
}

- (void)preferenceChanged:(NSNotification *)notification {
    if (self.panel.sheetParent) [self refresh:nil];
}

- (void)refresh:(NSString *)failure {
    NSError *startupError = nil, *searchError = nil;
    BOOL restore = [VeinSession restoreOnStartup:&startupError];
    NSString *provider = [VeinSearch providerIdentifierWithError:&searchError];
    self.startup.state = restore ? NSControlStateValueOn : NSControlStateValueOff;
    [self.search selectItemAtIndex:[self.search indexOfItemWithRepresentedObject:provider]];
    self.matches.state = VeinAddressMatches.enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.defaults.enabled = !startupError && !searchError;
    if (!failure && !self.defaults.enabled) {
        failure = startupError ? @"Couldn’t read saved preferences. Check your profile and reopen Settings."
                               : @"Couldn’t read the search provider. Choose a provider or Search Off to save a new setting.";
    }
    self.status.stringValue = failure ?: DefaultsHelp;
    self.status.textColor = failure ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
    if (failure) {
        NSAccessibilityPostNotificationWithUserInfo(NSApp, NSAccessibilityAnnouncementRequestedNotification,
            @{NSAccessibilityAnnouncementKey: failure, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh)});
    }
}

- (void)changeMatches:(NSButton *)button {
    if (![VeinAddressMatches setEnabled:button.state == NSControlStateValueOn]) {
        [self refresh:@"Couldn’t save the local address matches preference. Try again."];
    }
}

- (void)changeSearch:(NSPopUpButton *)button {
    if (![VeinSearch setProviderIdentifier:button.selectedItem.representedObject error:NULL]) {
        [self refresh:@"Couldn’t save the search provider. Check your selection and try again."];
    }
}

- (void)changeStartup:(NSButton *)button {
    if (![VeinSession setRestoreOnStartup:button.state == NSControlStateValueOn error:NULL]) {
        [self refresh:@"Couldn’t save the startup preference. Try again."];
    }
}

- (void)restoreDefaults:(id)sender {
    NSString *provider = self.search.selectedItem.representedObject;
    uint8_t changes = vein_settings_defaults(self.startup.state == NSControlStateValueOn,
        provider.UTF8String, [provider lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
    // Change search last so a startup failure cannot silently turn search on.
    if ((changes & FreshStart) && ![VeinSession setRestoreOnStartup:NO error:NULL]) {
        [self refresh:@"Couldn’t restore defaults. Your preferences haven’t changed."];
        return;
    }
    if (self.matches.state == NSControlStateValueOn && ![VeinAddressMatches setEnabled:NO]) {
        [self refresh:@"Couldn’t turn off local matches. Check the remaining settings and try again."];
        return;
    }
    if ((changes & GoogleSearch) && ![VeinSearch setProviderIdentifier:@"google" error:NULL]) {
        [self refresh:(changes & FreshStart)
            ? @"Startup was reset, but the search provider couldn’t be saved."
            : @"Couldn’t restore the default search provider. Try again."];
        return;
    }
    [self refresh:nil];
}
@end
