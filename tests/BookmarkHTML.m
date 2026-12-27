#import "TestApp.h"
#import "Profile.h"
#import <objc/runtime.h>
#import <sys/stat.h>

#define Check(...) do { if (!(__VA_ARGS__)) { \
    fprintf(stderr, "Bookmark HTML check failed at line %d\n", __LINE__); exit(1); \
} } while (0)

static VeinBrowser *owner;
static NSURL *choice;
static BOOL cancel;
static NSString *const Key = @"bookmarks.items.v1";

static NSArray *Rows(void) {
    NSError *error = nil;
    NSArray *rows = [NSClassFromString(@"VeinProfile") objectForKey:Key error:&error];
    Check(!error);
    return rows ?: @[];
}

static void Set(NSString *key, id value) {
    Check([NSClassFromString(@"VeinProfile") setObject:value forKey:key error:NULL]);
}

// Substitute just the system file choice. Use the real menu, preview,
// confirmation buttons, profile, error sheets and app shutdown.
@interface BookmarkPicker : NSObject
@property NSString *message;
@property NSURL *URL;
@end

@implementation BookmarkPicker
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))done {
    Check(window == owner.window && self.message.length);
    self.URL = choice;
    done(cancel ? NSModalResponseCancel : NSModalResponseOK);
}
@end

static void Choose(NSString *command, NSURL *url, BOOL cancelled) {
    choice = url;
    cancel = cancelled;
    NSMenu *menu = [NSApp.mainMenu itemWithTitle:@"Bookmarks"].submenu;
    NSInteger index = [menu indexOfItemWithTitle:command];
    Check(index >= 0);
    [menu performActionForItemAtIndex:index];
}

static id Find(NSView *view, NSString *text) {
    if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:text]) return view;
    if ([view isKindOfClass:NSTextField.class] && [[(NSTextField *)view stringValue] containsString:text]) return view;
    for (NSView *child in view.subviews) {
        id match = Find(child, text);
        if (match) return match;
    }
    return nil;
}

#define Await(condition) do { \
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:10]; \
    while (!(condition)) { \
        Check(limit.timeIntervalSinceNow > 0); \
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]]; \
    } \
} while (0)

static id Sheet(NSString *text) {
    return Find(owner.window.attachedSheet.contentView, text);
}

static void Click(NSString *title) {
    NSWindow *sheet = owner.window.attachedSheet;
    NSButton *button = Sheet(title);
    Check(button.enabled);
    [button performClick:nil];
    Await(owner.window.attachedSheet != sheet);
}

static NSURL *File(NSString *name) {
    return [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:name]];
}

static void Preview(NSString *name, NSString *summary) {
    NSURL *url = [name containsString:@"/"] ? [NSURL fileURLWithPath:name] : File(name);
    Choose(@"Import Bookmarks…", url, NO);
    Await(Sheet(@"Import") || Sheet(@"OK"));
    Check(Sheet(@"Top level") && Sheet(summary));
}

static void CheckRows(void) {
    NSArray *rows = Rows();
    Check([[rows valueForKey:@"title"] isEqual:@[@"Original", @"Café & 東京", @"🌱 <b> \"one\" 'two'",
        @"Nested", @"Same address, different folder", @"Last", @"Favorites", @"A &amp; B", @"Favorites",
        @"Second", @"Other Bookmarks", @"Moon 🌙", @"Empty", @"Inert"]]);
    NSArray *parents = @[@(-1), @(-1), @1, @1, @3, @(-1), @(-1), @6, @(-1), @8, @(-1), @10, @10, @(-1)];
    for (NSUInteger i = 0; i < rows.count; i++) {
        NSInteger parent = [parents[i] integerValue];
        Check([rows[i][@"parent"] isEqual:parent < 0 ? @"" : rows[parent][@"id"]]);
    }
    Check([rows[2][@"url"] isEqual:@"https://example.test/?a=1&b=2#here"]);
    Check([rows[4][@"url"] isEqual:rows[2][@"url"]]);
    Check([rows[13][@"url"] hasPrefix:@"http://127.0.0.1:"] && [rows[13][@"url"] hasSuffix:@"/link"]);
}

static void Import(void) {
    NSString *chrome = @"tests/fixtures/bookmarks/chrome.html";
    NSString *safari = @"tests/fixtures/bookmarks/safari.html";
    NSString *firefox = @"tests/fixtures/bookmarks/firefox.html";
    NSArray *old = @[@{@"title": @"Original", @"url": @"https://example.test/"}];
    Preview(@"depth.html", @"32 accepted, 0 duplicates, 0 skipped");
    Click(@"Import");
    Check([Rows()[0][@"title"] isEqual:@"Untitled Folder"] && [Rows()[1][@"title"] isEqual:@"Untitled Folder"]);
    Preview(@"depth.html", @"0 accepted, 32 duplicates, 0 skipped");
    Click(@"OK");

    Preview(@"escaped.html", @"1 accepted, 0 duplicates, 1 skipped");
    Check(Sheet(@"64 KiB"));
    Click(@"Import");
    Check([Rows().lastObject[@"title"] length] == 11000);

    Set(Key, old);
    __block NSUInteger changes = 0;
    [NSNotificationCenter.defaultCenter addObserverForName:@"VeinBookmarksChanged" object:nil queue:nil
                                               usingBlock:^(NSNotification *note) { changes++; }];
    Choose(@"Import Bookmarks…", File(@"malformed.html"), YES);
    Choose(@"Import Bookmarks…", File(@"missing.html"), NO);
    Await(Sheet(@"permission to read"));
    Click(@"OK");
    for (NSString *name in @[@"oversize.html", @"deep.html", @"items.html", @"folders.html",
                              @"field.html", @"encoding.html", @"malformed.html"]) {
        Choose(@"Import Bookmarks…", File(name), NO);
        Await(Sheet(@"OK"));
        Check(Sheet(@"Couldn’t import"));
        Click(@"OK");
    }
    NSString *summary = @"5 accepted, 2 duplicates, 0 skipped";
    Preview(chrome, summary);
    Click(@"Cancel");
    Check([Rows() isEqual:old] && changes == 0);

    Preview(chrome, summary);
    Set(Key, @[]);
    Click(@"Import");
    Await(Sheet(@"changed"));
    Click(@"OK");
    Check(!Rows().count && changes == 0);
    Set(Key, old);

    Preview(chrome, summary);
    NSURL *profile = File(@"Library/Application Support/Vein");
    Check(!chmod(profile.fileSystemRepresentation, 0500));
    Click(@"Import");
    Await(Sheet(@"permissions"));
    Check(!chmod(profile.fileSystemRepresentation, 0700));
    Click(@"OK");
    Check([Rows() isEqual:old] && changes == 0);

    Preview(chrome, summary);
    Click(@"Import");
    Check(Rows().count == 6 && changes == 1);
    Preview(safari, @"4 accepted, 0 duplicates, 0 skipped");
    Click(@"Import");
    Preview(firefox, @"3 accepted, 0 duplicates, 0 skipped");
    Click(@"Import");
    Preview(@"hostile.html", @"1 accepted, 0 duplicates, 7 skipped");
    Click(@"Import");
    CheckRows();

    NSArray *before = Rows();
    Preview(chrome, @"0 accepted, 7 duplicates, 0 skipped");
    Click(@"OK");
    Preview(safari, @"0 accepted, 4 duplicates, 0 skipped");
    Click(@"OK");
    Check([Rows() isEqual:before] && changes == 4);
}

void VeinTest(VeinBrowser *browser) {
    owner = browser;
    class_replaceMethod(object_getClass(NSOpenPanel.class), @selector(openPanel),
        imp_implementationWithBlock(^id(id cls) { return [BookmarkPicker new]; }), "@@:");
    NSString *phase = NSProcessInfo.processInfo.environment[@"VEIN_HTML_PHASE"];
    if ([phase isEqual:@"import"]) Import();
    else CheckRows();
    VeinTestPass(browser);
}
