#import "TestApp.h"
#import "Menus.h"
#import "Profile.h"
#import "Private.h"
#import "Permissions.h"
#import "Tabs.h"
#import "Search.h"
#import "Session.h"
#import <sys/stat.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Settings check failed on line %d\n", __LINE__); exit(1); \
} } while (0)

#define WAIT(condition) do { \
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5]; \
    while (!(condition)) { \
        CHECK(deadline.timeIntervalSinceNow > 0); \
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; \
    } \
} while (0)

static NSEvent *Key(NSWindow *window, NSString *text, unsigned short code, NSEventModifierFlags flags) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
                          timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
                            context:nil characters:text charactersIgnoringModifiers:text isARepeat:NO keyCode:code];
}

static void Tab(NSWindow *panel) {
    [panel sendEvent:Key(panel, @"\t", 48, 0)];
}

static void Space(NSWindow *panel) {
    [panel sendEvent:Key(panel, @" ", 49, 0)];
}

static BOOL Shows(NSView *view, NSString *text) {
    if (view.hidden) return NO;
    if ([view isKindOfClass:NSTextField.class] && [((NSTextField *)view).stringValue containsString:text]) return YES;
    for (NSView *child in view.subviews) if (Shows(child, text)) return YES;
    return NO;
}

static void Select(NSPopUpButton *picker, NSString *identifier) {
    [picker selectItemAtIndex:[picker indexOfItemWithRepresentedObject:identifier]];
    CHECK([picker sendAction:picker.action to:picker.target]);
}

static NSWindow *OpenSettings(VeinBrowser *browser) {
    NSMenu *menu = VeinMenu(browser, @"Vein");
    CHECK([menu itemWithTitle:@"Settings…"]);
    CHECK([menu performKeyEquivalent:Key(browser.window, @",", 43, NSEventModifierFlagCommand)]);
    NSWindow *panel = browser.window.attachedSheet;
    CHECK([panel.title isEqual:@"Settings"]);
    return panel;
}

static void CheckMinimized(VeinBrowser *browser) {
    NSMenu *menu = VeinMenu(browser, @"Vein");
    NSMenuItem *settings = [menu itemWithTitle:@"Settings…"];
    NSMenuItem *about = [menu itemWithTitle:@"About Vein"];
    [browser.window miniaturize:nil];
    WAIT(browser.window.miniaturized);
    [menu update];
    CHECK(!settings.enabled && !about.enabled);
    [browser.window deminiaturize:nil];
    WAIT(!browser.window.miniaturized && browser.window.visible);
    [menu update];
    CHECK(settings.enabled && about.enabled);
}

static void CheckWindows(NSPopUpButton *normalPicker) {
    VeinBrowser *other = [VeinPrivate openWindow];
    NSWindow *panel = OpenSettings(other);
    CHECK(Shows(panel.contentView, @"Open a regular window"));
    Tab(panel);
    NSPopUpButton *picker = (NSPopUpButton *)panel.firstResponder;
    CHECK([picker isKindOfClass:NSPopUpButton.class]);
    Select(picker, @"duckduckgo");
    CHECK([normalPicker.selectedItem.representedObject isEqual:@"duckduckgo"]);
    Select(normalPicker, @"off");
    CHECK([picker.selectedItem.representedObject isEqual:@"off"]);
    Tab(panel);
    // The two controls for the regular profile must be disabled here.
    CHECK([[(NSButton *)panel.firstResponder title] isEqual:@"Restore Defaults"]);
    // Dvorak-QWERTY Command sends W where the unmodified key is a comma.
    NSEvent *close = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:panel.windowNumber context:nil characters:@"w" charactersIgnoringModifiers:@","
        isARepeat:NO keyCode:13];
    CHECK([panel performKeyEquivalent:close] && !other.window.attachedSheet);
    [other.window close];
}

// Replacing the last regular window keeps shared preferences and restores
// access to the regular data store while a private window remains open.
static VeinBrowser *CheckReplacement(VeinBrowser *original) {
    VeinBrowser *private = [VeinPrivate openWindow];
    [original.window performClose:nil];
    CHECK(!original.webView && !private.webView.configuration.websiteDataStore.isPersistent);
    NSWindow *privatePanel = OpenSettings(private);
    NSButton *startup = (NSButton *)privatePanel.firstResponder;
    CHECK(startup.state == NSControlStateValueOff);
    Space(privatePanel);
    CHECK(startup.state == NSControlStateValueOn);

    VeinBrowser *replacement = [VeinBrowser openWindowWithPrivateDataStore:nil];
    CHECK(!replacement.privateBrowsing && replacement.webView.configuration.websiteDataStore.isPersistent);
    NSWindow *panel = OpenSettings(replacement);
    CHECK([(NSButton *)panel.firstResponder state] == NSControlStateValueOn);
    Space(panel);
    CHECK(startup.state == NSControlStateValueOff && ![VeinSession restoreOnStartup:NULL]);
    [panel sendEvent:Key(panel, @"\033", 53, 0)];
    [privatePanel sendEvent:Key(privatePanel, @"\033", 53, 0)];
    [private.window performClose:nil];
    return replacement;
}

static void CheckFailures(NSWindow *panel, NSButton *startup, NSPopUpButton *picker, NSString *home) {
    // Keep the profile readable while blocking atomic replacements.
    NSString *directory = [home stringByAppendingPathComponent:@"Library/Application Support/Vein"];
    CHECK(chmod(directory.fileSystemRepresentation, 0500) == 0);
    Tab(panel);
    NSButton *matches = (NSButton *)panel.firstResponder;
    CHECK([matches.title isEqual:@"Show local address matches"]);
    Space(panel);
    CHECK(Shows(panel.contentView, @"Couldn’t save the local address matches preference"));
    CHECK(matches.state == NSControlStateValueOff);
    [panel sendEvent:Key(panel, @"\031", 48, NSEventModifierFlagShift)];
    CHECK(panel.firstResponder == picker);
    Select(picker, @"google");
    CHECK(Shows(panel.contentView, @"Couldn’t save the search provider"));
    CHECK([picker.selectedItem.representedObject isEqual:@"off"]);
    [panel sendEvent:Key(panel, @"\031", 48, NSEventModifierFlagShift)];
    CHECK(panel.firstResponder == startup);
    Space(panel);
    CHECK(chmod(directory.fileSystemRepresentation, 0700) == 0);
    CHECK(Shows(panel.contentView, @"Couldn’t save the startup preference"));
    CHECK(startup.state == NSControlStateValueOff && ![VeinSession restoreOnStartup:NULL]);

    Space(panel);
    for (int i = 0; i < 5; i++) Tab(panel);
    CHECK([[(NSButton *)panel.firstResponder title] isEqual:@"Restore Defaults"]);
    CHECK(chmod(directory.fileSystemRepresentation, 0500) == 0);
    Space(panel);
    CHECK(chmod(directory.fileSystemRepresentation, 0700) == 0);
    CHECK(Shows(panel.contentView, @"Couldn’t restore defaults"));
    CHECK(startup.state == NSControlStateValueOn && [VeinSession restoreOnStartup:NULL]);
    CHECK([VeinSearch.providerIdentifier isEqual:@"off"]);

    // Fail only the second write, after the first has committed.
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    id observer = [center addObserverForName:VeinStartupPreferenceDidChangeNotification
                                     object:nil queue:nil usingBlock:^(NSNotification *note) {
        CHECK(chmod(directory.fileSystemRepresentation, 0500) == 0);
    }];
    Space(panel);
    [center removeObserver:observer];
    CHECK(chmod(directory.fileSystemRepresentation, 0700) == 0);
    CHECK(Shows(panel.contentView, @"Startup was reset"));
    CHECK(startup.state == NSControlStateValueOff && ![VeinSession restoreOnStartup:NULL]);
    CHECK([picker.selectedItem.representedObject isEqual:@"off"]);
    CHECK([VeinSearch.providerIdentifier isEqual:@"off"]);
    Space(panel);
    CHECK([VeinSearch.providerIdentifier isEqual:@"google"]);
    CHECK(!Shows(panel.contentView, @"Startup was reset"));
}

static void CheckAbout(VeinBrowser *browser) {
    NSMenu *menu = VeinMenu(browser, @"Vein");
    NSInteger index = [menu indexOfItemWithTitle:@"About Vein"];
    CHECK(index >= 0);
    [menu performActionForItemAtIndex:index];
    NSWindow *sheet = browser.window.attachedSheet;
    NSBundle *engine = [NSBundle bundleForClass:WKWebView.class];
    NSString *webKit = [engine objectForInfoDictionaryKey:@"CFBundleVersion"];
    CHECK(webKit.length && Shows(sheet.contentView, [@"WebKit " stringByAppendingString:webKit]));
    NSBundle *app = NSBundle.mainBundle;
    NSString *version = [NSString stringWithFormat:@"Vein %@ (build %@)",
        [app objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
        [app objectForInfoDictionaryKey:@"CFBundleVersion"]];
    CHECK(Shows(sheet.contentView, version));
    [browser.window endSheet:sheet];
}

static void CheckPrivacy(VeinBrowser *browser, BOOL clear) {
    NSMenu *menu = VeinMenu(browser, @"Vein");
    [menu performActionForItemAtIndex:[menu indexOfItemWithTitle:@"Settings…"]];
    NSWindow *panel = browser.window.attachedSheet;
    CHECK([panel.title isEqual:@"Settings"]);
    Tab(panel);
    Tab(panel);
    Tab(panel);
    if (clear) Tab(panel);
    Space(panel);
    // Clear Browsing Data first asks WebKit for the site's local records.
    WAIT(browser.window.attachedSheet && browser.window.attachedSheet != panel);
    NSWindow *sheet = browser.window.attachedSheet;
    CHECK(Shows(sheet.contentView, clear ? @"Clear Browsing Data" : @"Site Permissions"));
    [browser.window endSheet:sheet returnCode:NSAlertFirstButtonReturn];
}

void VeinTest(VeinBrowser *browser) {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *stage = env[@"VEIN_SETTINGS_STAGE"];
    NSString *home = env[@"VEIN_TEST_HOME"];
    CHECK(home.length && [home.stringByResolvingSymlinksInPath isEqual:NSHomeDirectory().stringByResolvingSymlinksInPath]);
    NSString *download = [home stringByAppendingPathComponent:@"sample.txt"];
    NSDictionary *permissions = @{@"https://127.0.0.1": @{@"camera": @NO}};
    NSString *record = @"history.visits";
    NSArray *visits = @[@{@"id": @"sample", @"title": @"Saved page", @"time": [NSDate dateWithTimeIntervalSince1970:1],
                          @"url": @"http://127.0.0.1/saved"}];

    if ([stage isEqual:@"verify"]) CheckMinimized(browser);
    NSWindow *panel = OpenSettings(browser);
    NSButton *startup = (NSButton *)panel.firstResponder;
    CHECK([startup isKindOfClass:NSButton.class] && [startup.title containsString:@"startup"]);

    if ([stage isEqual:@"change"]) {
        CHECK(startup.state == NSControlStateValueOff);
        Space(panel);
        CHECK(startup.state == NSControlStateValueOn && [VeinSession restoreOnStartup:NULL]);
        Tab(panel);
        Tab(panel);
        NSButton *matches = (NSButton *)panel.firstResponder;
        CHECK([matches.title isEqual:@"Show local address matches"] && matches.state == NSControlStateValueOff);
        Space(panel);
        CHECK(matches.state == NSControlStateValueOn);
        CHECK([VeinProfile setObject:visits forKey:record error:NULL]);
        CHECK([VeinProfile setObject:permissions forKey:@"permissions.media" error:NULL]);
        CHECK([@"saved" writeToFile:download atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    } else {
        BOOL restore = [stage isEqual:@"restore"];
        CHECK(restore || [stage isEqual:@"verify"]);
        CHECK(startup.state == restore && [VeinSession restoreOnStartup:NULL] == restore);
        CHECK([[VeinProfile objectForKey:record error:NULL] isEqual:visits]);
        CHECK([[NSString stringWithContentsOfFile:download encoding:NSUTF8StringEncoding error:NULL] isEqual:@"saved"]);
        Tab(panel);
        NSPopUpButton *picker = (NSPopUpButton *)panel.firstResponder;
        CHECK([picker isKindOfClass:NSPopUpButton.class]);
        CHECK([picker.selectedItem.representedObject isEqual:@"google"]);
        Tab(panel);
        NSButton *matches = (NSButton *)panel.firstResponder;
        CHECK([matches.title isEqual:@"Show local address matches"] && matches.state == restore);
        if (restore) {
            Tab(panel);
            CHECK([[(NSButton *)panel.firstResponder title] isEqual:@"Site Permissions…"]);
            Tab(panel);
            CHECK([[(NSButton *)panel.firstResponder title] isEqual:@"Clear Browsing Data…"]);
            Tab(panel);
            CHECK([[(NSButton *)panel.firstResponder title] isEqual:@"Restore Defaults"]);
            Space(panel);
            CHECK(matches.state == NSControlStateValueOff);
            CHECK(startup.state == NSControlStateValueOff && ![VeinSession restoreOnStartup:NULL]);
        } else {
            [panel sendEvent:Key(panel, @"\031", 48, NSEventModifierFlagShift)];
            CHECK(panel.firstResponder == picker);
            CheckWindows(picker);
            CHECK([VeinSearch.providerIdentifier isEqual:@"off"]);
            CheckFailures(panel, startup, picker, home);
        }
    }
    if ([stage isEqual:@"change"]) {
        VeinTabs *tabs = [browser featureOfClass:VeinTabs.class];
        NSArray *before = tabs.webViews;
        CHECK([panel performKeyEquivalent:Key(panel, @"w", 13, NSEventModifierFlagCommand)]);
        CHECK(before.count && [tabs.webViews isEqual:before]);
    } else if ([stage isEqual:@"restore"]) {
        [panel sendEvent:Key(panel, @"\r", 36, 0)];
    } else {
        [panel sendEvent:Key(panel, @"\033", 53, 0)];
    }
    CHECK(!browser.window.attachedSheet);
    CHECK(!panel.preventsApplicationTerminationWhenModal);
    CHECK([[VeinPermissions decisionsWithError:NULL] isEqual:permissions]);
    if ([stage isEqual:@"verify"]) {
        NSMenu *menu = VeinMenu(browser, @"Vein");
        CHECK([VeinProfile setObject:@"invalid" forKey:@"search.provider" error:NULL]);
        panel = OpenSettings(browser);
        [menu update];
        CHECK(![menu itemWithTitle:@"Settings…"].enabled && ![menu itemWithTitle:@"About Vein"].enabled);
        CHECK(Shows(panel.contentView, @"Choose a provider or Search Off"));
        Tab(panel);
        NSPopUpButton *picker = (NSPopUpButton *)panel.firstResponder;
        CHECK([picker.selectedItem.representedObject isEqual:@"off"]);
        Select(picker, @"google");
        CHECK(!Shows(panel.contentView, @"Couldn’t read"));
        [panel sendEvent:Key(panel, @"\033", 53, 0)];
        [menu update];
        CHECK([menu itemWithTitle:@"Settings…"].enabled && [menu itemWithTitle:@"About Vein"].enabled);
        CheckAbout(browser);
        browser = CheckReplacement(browser);
        CheckPrivacy(browser, NO);
        CheckPrivacy(browser, YES);
        CHECK([[VeinProfile objectForKey:record error:NULL] isEqual:visits]);
        CHECK([[VeinPermissions decisionsWithError:NULL] isEqual:permissions]);
    }
    VeinTestPass(browser);
}
