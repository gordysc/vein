#import "TestApp.h"
#import "BookmarkCollection.h"
#import "Profile.h"
#import <objc/runtime.h>
#import <sys/stat.h>
#import <sys/resource.h>
#import <signal.h>
#import <unistd.h>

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
@property NSString *nameFieldStringValue;
@property BOOL extensionHidden;
@property NSArray *allowedContentTypes;
@end

@implementation BookmarkPicker
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))done {
    Check(window == owner.window && self.message.length);
    if (self.nameFieldStringValue) {
        Check([self.message containsString:@"personal information"]);
        Check([self.nameFieldStringValue isEqual:@"Bookmarks.html"] && !self.extensionHidden);
        Check(self.allowedContentTypes.count == 1);
    }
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

    // Entity decoder edge cases: case sensitivity, numeric boundaries, literals.
    NSString *entitiesHTML = @"<DL><DT><A HREF=\"https://example.test/?a=1&amp;b=2&#38;c=3\">"
        "&AMP;&Amp;&LT;&GT;&QUOT;&apos;&APOS;&nbsp;&NBSP;&#x00000041;&#000000065;&#;&#x;&bogus;&&amp;&amp;lt;&#x1F319;</A></DL>";
    Check([[entitiesHTML dataUsingEncoding:NSUTF8StringEncoding] writeToURL:File(@"entities.html") atomically:YES]);
    Preview(@"entities.html", @"1 accepted, 0 duplicates, 0 skipped");
    Click(@"Import");
    Check([Rows().lastObject[@"url"] isEqual:@"https://example.test/?a=1&b=2&c=3"]);
    Check([Rows().lastObject[@"title"] isEqual:@"&&Amp;<>\"'&APOS;\u00a0&NBSP;A&#000000065;&#;&#x;&bogus;&&&lt;🌙"]);

    // Reject invalid numeric entities and malformed UTF-8 (overlong, surrogate, >U+10FFFF, truncated).
    #define Bytes(s) [NSData dataWithBytes:(s) length:sizeof(s) - 1]
    NSArray<NSData *> *badInputs = @[
        Bytes("<DL><DT><H3>&#0;</H3><DL></DL></DL>"),
        Bytes("<DL><DT><H3>&#xD800;</H3><DL></DL></DL>"),
        Bytes("<DL><DT><H3>&#x110000;</H3><DL></DL></DL>"),
        Bytes("<DL><DT><H3>\xc0\xaf</H3><DL></DL></DL>"),
        Bytes("<DL><DT><H3>\xed\xa0\x80</H3><DL></DL></DL>"),
        Bytes("<DL><DT><H3>\xf4\x90\x80\x80</H3><DL></DL></DL>"),
        Bytes("<DL><DT><H3>\xf0\x9f\x8c</H3><DL></DL></DL>"),
    ];
    #undef Bytes
    for (NSUInteger i = 0; i < badInputs.count; i++) {
        NSURL *bad = File([NSString stringWithFormat:@"bad-%lu.html", (unsigned long)i]);
        Check([badInputs[i] writeToURL:bad atomically:YES]);
        Choose(@"Import Bookmarks…", bad, NO);
        Await(Sheet(@"OK"));
        Check(Sheet(@"Couldn’t import"));
        Click(@"OK");
    }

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

// Test an ill-formed page title directly, before plist serialization
// can normalize it or reject it on the way into the profile.
@interface VeinBookmarkHTML : NSObject
+ (NSData *)HTMLForRows:(NSArray *)rows failure:(NSString **)failure;
@end

static void Export(void) {
    // Verify canonical URL fast-path matches VeinBookmarkDestination on adversarial inputs.
    NSArray<NSString *> *urlCases = @[
        @"", @"http://example.test/", @"https://example.test/", @"https://example.test",
        @"https://example.test?a=1", @"https://example.test#f",
        @"HTTP://example.test/", @"https://EXAMPLE.TEST/Path",
        @"http://example.test:80/", @"https://example.test:443/",
        @"http://example.test:443/", @"https://example.test:80/",
        @"http://example.test:8080/a?b=1#c", @"http://example.test:1/", @"http://example.test:65535/",
        @"http://example.test:0/", @"http://example.test:65536/", @"http://example.test:080/",
        @"http://example.test:08080/", @"http://example.test:/",
        @"http://127.0.0.1:8080/x", @"http://[::1]/", @"http://[2001:db8::1]:8080/",
        @"http://xn--bcher-kva.example/", @"http://xn--invalid---/",
        @"https://user@example.test/", @"https://user:pass@example.test/",
        @"https://example.test/a%20b", @"https://example.test/a%2", @"https://example.test/a%GGb",
        @"https://example.test/a#b#c", @"https://example.test/a\\b", @"https://example.test/?a\\b",
        @"https://example.test/a[1]b", @"https://example.test/?a[1]=2",
        @"https://example.test/café", @"https://example.test/a b",
        @"https://example.test/\x01", @"file:///tmp/example", @"javascript:alert(1)",
        [@"🌙https://example.test/utf16?a=1&b=2" substringFromIndex:2],
    ];
    Check(VeinBookmarkDestinationString(nil) == nil);
    for (NSString *u in urlCases) {
        NSString *expected = VeinBookmarkDestination(u).absoluteString;
        NSString *actual = VeinBookmarkDestinationString(u);
        Check((!expected && !actual) || (expected && actual && [expected isEqualToString:actual]));
    }
    NSMutableString *mutableURL = [@"https://example.test/immutable" mutableCopy];
    NSString *copiedURL = VeinBookmarkDestinationString(mutableURL);
    [mutableURL appendString:@"/mutated"];
    Check([copiedURL isEqualToString:@"https://example.test/immutable"]);

    unichar units[] = {'a', 0xd800, 'b', 0xdc00, 0xd83c, 0xdf31, 0};
    NSString *broken = [NSString stringWithCharacters:units length:7];
    NSMutableString *chunkStr = [@"" stringByPaddingToLength:511 withString:@"a" startingAtIndex:0].mutableCopy;
    [chunkStr appendString:@"🌱&<>\"'"];
    NSString *latin1 = [[NSString alloc] initWithBytes:"Caf\xe9" length:4 encoding:NSISOLatin1StringEncoding];
    NSArray *input = @[
        @{@"title": broken, @"parent": @"", @"url": @"https://example.test/"},
        @{@"title": chunkStr.copy, @"parent": @"", @"url": @"https://example.test/chunk?a=1&b=2"},
        @{@"title": latin1, @"parent": @"", @"url": @"https://example.test/latin1"},
    ];
    NSString *failure = nil;
    NSData *bytes = [NSClassFromString(@"VeinBookmarkHTML") HTMLForRows:input failure:&failure];
    NSString *html = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    Check(!failure && [html containsString:@">a\uFFFDb\uFFFD🌱\uFFFD</A>"]);
    Check([html containsString:@"aaa🌱&amp;&lt;&gt;&quot;&#39;</A>"]);
    Check([html containsString:@"HREF=\"https://example.test/chunk?a=1&amp;b=2\""]);
    Check([html containsString:@">Café</A>"]);
    Check([broken characterAtIndex:1] == 0xd800);

    CheckRows();
    Set(@"test.other.data", @"never-export-profile");
    NSArray *before = Rows();
    NSURL *file = File(@"roundtrip.html");
    NSData *old = [@"old" dataUsingEncoding:NSUTF8StringEncoding];
    Check([old writeToURL:file atomically:YES]);
    Choose(@"Export Bookmarks…", file, YES);
    Check([[NSData dataWithContentsOfURL:file] isEqual:old]);

    NSArray *legacy = @[@{@"title": @"Safe", @"url": @"https://example.test/"},
                        @{@"title": @"Local", @"url": @"file:///tmp/example"},
                        @{@"title": @"Private", @"url": @"https://user:secret@example.test/"}];
    Set(Key, legacy);
    Choose(@"Export Bookmarks…", file, NO);
    Await(Sheet(@"Unsupported addresses: 2"));
    Check(!Sheet(@"secret") && [Rows() isEqual:legacy]);
    Click(@"OK");
    Check([[NSData dataWithContentsOfURL:file] isEqual:old]);
    Set(Key, before);

    // Force a real short write in this disposable test process.
    struct rlimit original;
    Check(!getrlimit(RLIMIT_FSIZE, &original));
    struct rlimit limited = original;
    limited.rlim_cur = 64;
    void (*handler)(int) = signal(SIGXFSZ, SIG_IGN);
    Check(handler != SIG_ERR && !setrlimit(RLIMIT_FSIZE, &limited));
    Choose(@"Export Bookmarks…", file, NO);
    Check(!setrlimit(RLIMIT_FSIZE, &original));
    signal(SIGXFSZ, handler);
    Await(Sheet(@"Couldn’t export"));
    Click(@"OK");
    Check([[NSData dataWithContentsOfURL:file] isEqual:old]);

    Choose(@"Export Bookmarks…", file, NO);
    Check([NSData dataWithContentsOfURL:file].length > old.length);
    Check([Rows() isEqual:before]);
    Set(Key, @[]);
    Preview(@"roundtrip.html", @"14 accepted, 0 duplicates, 0 skipped");
    Click(@"Import");
    CheckRows();

    // Children can precede parents in storage. Sibling order still matters.
    NSMutableArray *many = [NSMutableArray array];
    for (int i = 0; i < 5000; i++) {
        [many addObject:@{@"id": [NSString stringWithFormat:@"secret-id-%d", i],
                          @"parent": @"secret-folder", @"title": [NSString stringWithFormat:@"Page %d", i],
                          @"url": [NSString stringWithFormat:@"https://example.test/%d", i]}];
    }
    [many addObject:@{@"id": @"secret-folder", @"parent": @"", @"title": @"<Folder> & \"Quotes\""}];
    Set(Key, many);
    Choose(@"Export Bookmarks…", File(@"many.html"), NO);
    Check([Rows() isEqual:many]);
}

// Stop before Foundation can clean up the partial file. The parent checks
// its contents to distinguish the export from an unrelated oversized write.
static void InterruptWrite(int signalNumber) {
    static const char marker[] = "Interrupted bookmark write\n";
    write(STDERR_FILENO, marker, sizeof(marker) - 1);
    kill(getpid(), SIGKILL);
}

static void InterruptedExport(void) {
    NSURL *file = File(@"interrupted.html");
    Check([NSData dataWithContentsOfURL:file].length > 0);
    Set(Key, @[@{@"title": @"Interrupted export", @"url": @"https://example.test/"}]);
    struct rlimit limit;
    Check(!getrlimit(RLIMIT_FSIZE, &limit));
    limit.rlim_cur = 64;
    Check(signal(SIGXFSZ, InterruptWrite) != SIG_ERR && !setrlimit(RLIMIT_FSIZE, &limit));
    Choose(@"Export Bookmarks…", file, NO);
    Check(NO);
}

void VeinTest(VeinBrowser *browser) {
    owner = browser;
    class_replaceMethod(object_getClass(NSOpenPanel.class), @selector(openPanel),
        imp_implementationWithBlock(^id(id cls) { return [BookmarkPicker new]; }), "@@:");
    class_replaceMethod(object_getClass(NSSavePanel.class), @selector(savePanel),
        imp_implementationWithBlock(^id(id cls) { return [BookmarkPicker new]; }), "@@:");
    NSString *phase = NSProcessInfo.processInfo.environment[@"VEIN_HTML_PHASE"];
    if ([phase isEqual:@"interrupt"]) InterruptedExport();
    else if ([phase isEqual:@"empty"]) {
        Choose(@"Export Bookmarks…", File(@"empty.html"), NO);
        Check([NSData dataWithContentsOfURL:choice].length && !Rows().count);
    } else if ([phase isEqual:@"import"]) Import();
    else Export();
    VeinTestPass(browser);
}
