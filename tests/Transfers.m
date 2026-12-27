#import "TestApp.h"
#import "Bookmarks.h"
#import "History.h"
#import "Navigation.h"
#import "Profile.h"
#import "Tabs.h"
#import "Transfers.h"
#import <objc/runtime.h>
#import <sys/stat.h>

#define Check(condition) do { if (!(condition)) { fprintf(stderr, "Transfers failed at line %d\n", __LINE__); exit(1); } } while (0)

static NSURL *folder;
static int uploads, saves;

// Supply only picker decisions. WebKit, the UI delegate, navigation policy,
// download bytes, destination handling and the row actions all run normally.
@interface UploadPicker : NSObject
@property BOOL canChooseFiles, canChooseDirectories, allowsMultipleSelection;
@property NSString *message;
@property NSArray<NSURL *> *URLs;
@end
@implementation UploadPicker
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))done {
    Check(self.canChooseFiles && !self.canChooseDirectories);
    Check(self.allowsMultipleSelection == (uploads == 2));
    NSURL *one = [folder URLByAppendingPathComponent:@"one.txt"];
    NSURL *two = [folder URLByAppendingPathComponent:@"two.txt"];
    self.URLs = self.allowsMultipleSelection ? @[one, two] : @[one];
    done(uploads++ == 0 ? NSModalResponseCancel : NSModalResponseOK);
}
@end

// An OK from NSSavePanel includes its own overwrite approval. Simulate
// that boundary, keeping the production sheet tracking and completion code.
static void (^choose)(NSString *, void (^)(NSURL *));
@interface SavePicker : NSObject
@property NSString *message, *nameFieldStringValue;
@property BOOL extensionHidden;
@property NSURL *URL;
@end
@implementation SavePicker
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))done {
    Check([self.message containsString:@"127.0.0.1"]);
    saves++;
    choose(self.nameFieldStringValue, ^(NSURL *url) {
        self.URL = url;
        done(url ? NSModalResponseOK : NSModalResponseCancel);
    });
}
@end

static void Wait(BOOL (^predicate)(void), int line) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!predicate()) {
        if (limit.timeIntervalSinceNow < 0) {
            fprintf(stderr, "Transfers timed out at line %d\n", line);
            exit(1);
        }
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}
#define Await(condition) Wait(^BOOL{ return (condition); }, __LINE__)

static id Script(WKWebView *view, NSString *script) {
    __block id result;
    __block BOOL done = NO;
    [view evaluateJavaScript:script completionHandler:^(id value, NSError *error) {
        Check(!error);
        result = value;
        done = YES;
    }];
    Await(done);
    return result;
}

static BOOL Clean(void) {
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder.path error:nil];
    Check(files != nil);
    for (NSString *name in files) if ([name hasPrefix:@".vein-"]) return NO;
    return YES;
}

static void ClickDownload(WKWebView *view) {
    NSPoint location = NSMakePoint(40, view.flipped ? 25 : NSHeight(view.bounds) - 25);
    NSView *target = [view hitTest:[view convertPoint:location toView:view.superview]];
    Check(target);
    for (NSNumber *type in @[@(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp)]) {
        NSEvent *event = [NSEvent mouseEventWithType:type.integerValue
            location:[view convertPoint:location toView:nil] modifierFlags:0
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber
            context:nil eventNumber:1 clickCount:1 pressure:1];
        if (event.type == NSEventTypeLeftMouseDown) [target mouseDown:event];
        else [target mouseUp:event];
    }
}

void VeinTest(VeinBrowser *browser) {
    VeinTransfers *transfers = [browser featureOfClass:NSClassFromString(@"VeinTransfers")];
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    Check(transfers && tabs);
    NSURL *base = [NSURL URLWithString:NSProcessInfo.processInfo.environment[@"VEIN_TRANSFER_URL"]];
    Check([base.host isEqual:@"127.0.0.1"]);
    NSString *temporary = NSProcessInfo.processInfo.environment[@"VEIN_TRANSFER_TMP"];
    Check(temporary.length > 0);
    folder = [NSURL fileURLWithPath:[temporary stringByAppendingPathComponent:@"test-files"]];
    Check([NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:NO attributes:nil error:nil]);
    NSData *old = [@"old" dataUsingEncoding:NSUTF8StringEncoding];
    for (NSString *name in @[@"one.txt", @"two.txt", @"report.bin"]) {
        Check([old writeToURL:[folder URLByAppendingPathComponent:name] atomically:YES]);
    }
    NSURL *report = [folder URLByAppendingPathComponent:@"report.bin"];
    __block NSArray<NSURL *> *revealed;
    class_replaceMethod(NSWorkspace.class, @selector(activateFileViewerSelectingURLs:),
        imp_implementationWithBlock(^(__unused id self, NSArray<NSURL *> *files) { revealed = files; }), "v@:@");
    class_replaceMethod(object_getClass(NSOpenPanel.class), @selector(openPanel),
                        imp_implementationWithBlock(^id(__unused id cls) { return [UploadPicker new]; }), "@@:");
    class_replaceMethod(object_getClass(NSSavePanel.class), @selector(savePanel),
                        imp_implementationWithBlock(^id(__unused id cls) { return [SavePicker new]; }), "@@:");
    choose = ^(NSString *name, void (^done)(NSURL *)) {
        Check([name isEqual:@"report.bin"] || [name isEqual:@"slow.bin"] || [name isEqual:@"new.bin"]);
        // Decline the first duplicate, approve for the interrupted attempt and retry.
        done(saves == 2 ? nil : [folder URLByAppendingPathComponent:name]);
    };

    WKWebView *view = browser.webView;
    WKWebView *upload = [tabs openRequest:[NSURLRequest requestWithURL:base] background:NO];
    Await([upload.title isEqual:@"Files"] && !upload.loading);
    Script(upload, @"single.click()");
    Await(uploads == 1);
    Check([Script(upload, @"single.files.length") intValue] == 0);
    Script(upload, @"single.click()");
    Await(uploads == 2 && [Script(upload, @"single.files.length") intValue] == 1);
    Check([Script(upload, @"single.files[0].name") isEqual:@"one.txt"]);
    Script(upload, @"many.click()");
    Await(uploads == 3 && [Script(upload, @"many.files.length") intValue] == 2);
    Check([Script(upload, @"Array.from(many.files, f=>f.name).join()") isEqual:@"one.txt,two.txt"]);

    [tabs closeWebViewWithoutConfirmation:upload];
    Await(browser.webView == view);

    NSArray *items = [transfers valueForKey:@"items"];
    WKWebView *downloader = [tabs openRequest:[NSURLRequest requestWithURL:base] background:NO];
    Await([downloader.title isEqual:@"Files"] && !downloader.loading);
    Script(downloader, @"slow.click()");
    Await(items.count == 1 && !Clean());
    id slow = items.lastObject;
    Await([[[slow valueForKey:@"download"] progress] completedUnitCount] > 0);
    Check([[slow valueForKeyPath:@"title.stringValue"] containsString:@"Downloading"]);
    Check([[slow valueForKeyPath:@"detail.stringValue"] containsString:@"127.0.0.1"]);
    Check([[slow valueForKeyPath:@"detail.stringValue"] containsString:folder.path]);
    [tabs closeWebView:downloader];
    Await(browser.webView == view);
    NSButton *cancel = [slow valueForKey:@"button"];
    Await(!NSIsEmptyRect(cancel.visibleRect));
    [cancel performClick:nil];
    Await([[slow valueForKeyPath:@"title.stringValue"] containsString:@"Cancelled"] && Clean());
    Check(![NSFileManager.defaultManager fileExistsAtPath:[folder.path stringByAppendingPathComponent:@"slow.bin"]]);

    NSURLRequest *duplicate = [NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"duplicate"]];
    WKWebView *source = [tabs openRequest:duplicate background:NO];
    Await(items.count == 2 && saves == 2);
    Check([[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Cancelled"]);
    Check(Clean() && [[NSData dataWithContentsOfURL:report] isEqual:old]);

    [tabs closeWebView:source];
    source = [tabs openRequest:[NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"retry"]] background:NO];
    Await(items.count == 3);
    id item = items.lastObject;
    Await([[item valueForKeyPath:@"title.stringValue"] containsString:@"Failed"]);
    Check(Clean() && saves == 3);
    Check([[NSData dataWithContentsOfURL:report] isEqual:old]);
    [tabs closeWebView:source];
    Await(browser.webView == view);
    Check([[item valueForKeyPath:@"button.title"] isEqual:@"Retry"]);
    [[item valueForKey:@"button"] performClick:nil];
    Await(saves == 4 && [[item valueForKeyPath:@"title.stringValue"] containsString:@"Completed"]);
    Check([[item valueForKeyPath:@"button.title"] isEqual:@"Show in Finder"]);
    NSMutableData *expected = [NSMutableData dataWithLength:256 * 1024];
    for (NSUInteger i = 0; i < expected.length; i++) ((uint8_t *)expected.mutableBytes)[i] = (uint8_t)i;
    Check(Clean() && [[NSData dataWithContentsOfURL:report] isEqual:expected]);
    [tabs openRequest:[NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"new"]] background:NO];
    Await(items.count == 4 && [[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Completed"]);
    NSURL *fresh = [folder URLByAppendingPathComponent:@"new.bin"];
    Check(Clean() && [[NSData dataWithContentsOfURL:fresh] isEqual:expected]);
    NSDictionary *quarantine;
    Check([fresh getResourceValue:&quarantine forKey:NSURLQuarantinePropertiesKey error:nil] && quarantine.count);
    Check(saves == 5 && !revealed);
    NSButton *reveal = [items.lastObject valueForKey:@"button"];
    Await(!NSIsEmptyRect(reveal.visibleRect));
    [reveal performClick:nil];
    Check(revealed.count == 1 && [revealed.firstObject.path isEqual:fresh.path]);
    Check([reveal.accessibilityLabel containsString:@"new.bin"]);

    // Replace the approved file before completion. The new file is protected
    // and the panel can save the staged bytes under a different name.
    NSURL *elsewhere = [folder URLByAppendingPathComponent:@"elsewhere" isDirectory:YES];
    Check([NSFileManager.defaultManager createDirectoryAtURL:elsewhere withIntermediateDirectories:NO
                                                  attributes:nil error:nil]);
    NSURL *other = [elsewhere URLByAppendingPathComponent:@"other.bin"];
    // Force a busy publication and then a cross-volume move without mounting
    // actual disks. The copy, its metadata and both cleanups are real.
    Method publish = class_getInstanceMethod(NSClassFromString(@"VeinTransfer"), @selector(movePayloadReplacing:));
    Check(publish);
    IMP publishNormally = method_getImplementation(publish);
    __block int attempts = 0;
    method_setImplementation(publish, imp_implementationWithBlock(^int(id self, BOOL replace) {
        attempts++;
        if (attempts == 2) return EBUSY;
        if (attempts == 3) {
            NSURL *staged = [[self valueForKey:@"stagingDirectory"] URLByAppendingPathComponent:@"payload"];
            // A distinctive non-executable mode makes metadata loss visible.
            Check(chmod(staged.fileSystemRepresentation, 0640) == 0);
            return EXDEV;
        }
        return ((int (*)(id, SEL, BOOL))publishNormally)(self, @selector(movePayloadReplacing:), replace);
    }));
    choose = ^(__unused NSString *name, void (^done)(NSURL *)) {
        if (saves == 6) {
            done(report);
            Check([old writeToURL:report atomically:YES]);
        } else {
            Check(saves >= 7 && saves <= 9);
            done(saves == 8 ? nil : other);
        }
    };
    [tabs openRequest:duplicate background:NO];
    Await(items.count == 5 && ![[items.lastObject valueForKey:@"saveAs"] isHidden]);
    Check(!Clean() && attempts == 2);
    [[items.lastObject valueForKey:@"saveAs"] performClick:nil];
    Check([[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Not saved"]);
    Check(!Clean() && ![[items.lastObject valueForKey:@"saveAs"] isHidden]);
    // The download finished on the network, but Save As still owns its bytes.
    Check(![browser.window.delegate windowShouldClose:browser.window]);
    Await(browser.window.attachedSheet != nil);
    [browser.window endSheet:browser.window.attachedSheet returnCode:NSAlertFirstButtonReturn];
    Await(!browser.window.attachedSheet);
    Check(!Clean() && ![[items.lastObject valueForKey:@"saveAs"] isHidden]);
    [[items.lastObject valueForKey:@"saveAs"] performClick:nil];
    Await([[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Completed"]);
    Check(attempts == 4 && saves == 9);
    struct stat saved;
    Check(stat(other.fileSystemRepresentation, &saved) == 0 && (saved.st_mode & 0777) == 0640);
    Check([other getResourceValue:&quarantine forKey:NSURLQuarantinePropertiesKey error:nil] && quarantine.count);
    Check([NSFileManager.defaultManager contentsOfDirectoryAtPath:elsewhere.path error:nil].count == 1);
    Check([[NSData dataWithContentsOfURL:report] isEqual:old]);
    Check(Clean() && [[NSData dataWithContentsOfURL:other] isEqual:expected]);

    // The initial exclusive rename can also report EEXIST before the
    // approved replacement discovers it needs a cross-volume copy.
    Check([old writeToURL:other atomically:YES]);
    __block int replacements = 0;
    method_setImplementation(publish, imp_implementationWithBlock(^int(id self, BOOL replace) {
        if (replace && ++replacements == 1) return EXDEV;
        return ((int (*)(id, SEL, BOOL))publishNormally)(self, @selector(movePayloadReplacing:), replace);
    }));
    choose = ^(__unused NSString *name, void (^done)(NSURL *)) {
        if (saves == 10) {
            done(report);
            Check([old writeToURL:report atomically:YES]);
        } else {
            Check(saves == 11);
            done(other);
        }
    };
    [tabs openRequest:duplicate background:NO];
    Await(items.count == 6 && [[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Completed"]);
    method_setImplementation(publish, publishNormally);
    Check(replacements == 2 && Clean() && [[NSData dataWithContentsOfURL:other] isEqual:expected]);
    Check([NSFileManager.defaultManager contentsOfDirectoryAtPath:elsewhere.path error:nil].count == 1);

    // Cancel before the main queue can accept a completed copy. The worker
    // must not recreate either staging file or disturb the existing target.
    Method copy = class_getInstanceMethod(NSClassFromString(@"VeinTransfer"), @selector(copyToDestinationVolume));
    Check(copy);
    IMP copyNormally = method_getImplementation(copy);
    method_setImplementation(copy, imp_implementationWithBlock(^(id self) {
        ((void (*)(id, SEL))copyNormally)(self, @selector(copyToDestinationVolume));
        [[self valueForKey:@"button"] performClick:nil];
    }));
    method_setImplementation(publish, imp_implementationWithBlock(^int(id self, BOOL replace) {
        return replace ? EXDEV : ((int (*)(id, SEL, BOOL))publishNormally)(self, @selector(movePayloadReplacing:), NO);
    }));
    Check([old writeToURL:other atomically:YES]);
    choose = ^(__unused NSString *name, void (^done)(NSURL *)) {
        if (saves == 12) {
            done(report);
            Check([old writeToURL:report atomically:YES]);
        } else {
            Check(saves == 13);
            done(other);
        }
    };
    [tabs openRequest:duplicate background:NO];
    Await(items.count == 7 && [[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Cancelled"]);
    method_setImplementation(copy, copyNormally);
    method_setImplementation(publish, publishNormally);
    Check(Clean() && [[NSData dataWithContentsOfURL:other] isEqual:old]);
    Check([NSFileManager.defaultManager contentsOfDirectoryAtPath:elsewhere.path error:nil].count == 1);

    // A second response while a save sheet is up is retryable, not a user cancellation.
    __block void (^held)(NSURL *);
    choose = ^(__unused NSString *name, void (^done)(NSURL *)) { held = [done copy]; };
    [tabs openRequest:duplicate background:NO];
    Await(held != nil);
    id pending = items.lastObject;
    [tabs openRequest:duplicate background:NO];
    Await(items.count == 9 && [[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Failed"]);
    Check([[items.lastObject valueForKeyPath:@"button.title"] isEqual:@"Retry"]);
    held(nil);
    held = nil;
    Check([[pending valueForKeyPath:@"title.stringValue"] containsString:@"Cancelled"]);

    Method supports = class_getInstanceMethod(NSClassFromString(@"VeinTransfer"), @selector(supportsExclusiveRename:));
    Check(supports);
    IMP original = method_setImplementation(supports, imp_implementationWithBlock(^BOOL(__unused id self, __unused NSURL *dir) { return NO; }));
    choose = ^(__unused NSString *name, void (^done)(NSURL *)) { done(report); };
    [tabs openRequest:duplicate background:NO];
    Await(items.count == 10 && [[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"safe saves"]);
    Check(Clean() && [[NSData dataWithContentsOfURL:report] isEqual:old]);
    method_setImplementation(supports, original);

    // Exercise the macOS 15.0 path without WKDownload.isUserInitiated.
    Method gesture = class_getInstanceMethod(transfers.class, @selector(wasUserInitiated:));
    Check(gesture);
    IMP oldGesture = method_setImplementation(gesture, imp_implementationWithBlock(^BOOL(__unused id self, __unused id download) { return NO; }));
    int before = saves;
    choose = ^(__unused NSString *name, void (^done)(NSURL *)) { done(nil); };
    WKWebView *same = [tabs openRequest:[NSURLRequest requestWithURL:base] background:NO];
    Await([same.title isEqual:@"Files"] && !same.loading);
    [same loadRequest:duplicate];
    Await(saves == before + 1);
    [same loadRequest:duplicate];
    Await(items.count == 12 && [[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Not started"]);
    Check(saves == before + 1);
    ClickDownload(same);
    Await(saves == before + 2);
    VeinNavigation *navigation = [browser featureOfClass:NSClassFromString(@"VeinNavigation")];
    Check([navigation submitAddress:duplicate.URL.absoluteString]);
    Await(saves == before + 3);
    Check([navigation submitAddress:duplicate.URL.absoluteString]);
    Await(saves == before + 4);
    // Contexts reports trusted input from embedded frames too. A click
    // on a frame's own link must rearm the same tab on macOS 15.0.
    Script(same, @"const frame = document.createElement('iframe');"
                 "frame.srcdoc = '<a style=display:block;height:70px href=/duplicate>Download</a>';"
                 "frame.style = 'position:fixed;inset:0;border:0'; document.body.append(frame); void 0");
    Await([Script(same, @"!!document.querySelector('iframe').contentDocument?.links.length") boolValue]);
    ClickDownload(same);
    Await(saves == before + 5);

    // Each explicit bookmark Open can ask again after the user cancels
    // the save panel, even without a new interaction in the web page.
    VeinBookmarks *bookmarks = [browser featureOfClass:NSClassFromString(@"VeinBookmarks")];
    NSArray *rows = @[@{@"title": @"Report", @"url": duplicate.URL.absoluteString}];
    Check([NSClassFromString(@"VeinProfile") setObject:rows forKey:@"bookmarks.items.v1" error:NULL]);
    for (int attempt = 1; attempt <= 2; attempt++) {
        [bookmarks showBookmarks:nil];
        NSButton *open = [bookmarks valueForKey:@"open"];
        Check(open.enabled && open.window == browser.window.attachedSheet);
        [open performClick:nil];
        Await(saves == before + 5 + attempt);
        Check(browser.webView == same);
    }
    // Neither a rejected command nor a programmatic navigation counts
    // as another interaction.
    Check(![navigation submitURL:[NSURL URLWithString:@"file:///"]]);
    Check([navigation openURL:duplicate.URL]);
    Await(items.count == 19 && [[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Not started"]);
    Check(saves == before + 7);
    // A previously visited page can become an attachment. Each
    // explicit History Open should be able to offer a fresh save panel.
    NSURL *changed = [base URLByAppendingPathComponent:@"changed"];
    [same loadRequest:[NSURLRequest requestWithURL:changed]];
    Await(!same.loading && [same.URL isEqual:changed] && [same.title isEqual:@"Files"]);
    Await([[[NSClassFromString(@"VeinProfile") objectForKey:@"history.visits" error:NULL] lastObject][@"url"]
           isEqual:changed.absoluteString]);
    VeinHistory *history = [browser featureOfClass:NSClassFromString(@"VeinHistory")];
    for (int attempt = 1; attempt <= 2; attempt++) {
        [history showHistory:nil];
        NSTableView *table = [history valueForKey:@"table"];
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        NSButton *open = [history valueForKey:@"openButton"];
        Check(open.enabled && open.window == browser.window.attachedSheet);
        [open performClick:nil];
        Await(saves == before + 7 + attempt);
        Check(browser.webView == same);
    }
    method_setImplementation(gesture, oldGesture);

    // Failed, cancelled and completed rows alone never need a warning.
    VeinTestMarkPassed();
    [NSApp terminate:nil];
}
