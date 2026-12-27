#import "TestApp.h"
#import "Tabs.h"
#import "Transfers.h"
#import <objc/runtime.h>

#define Check(condition) do { if (!(condition)) { fprintf(stderr, "Transfers failed at line %d\n", __LINE__); exit(1); } } while (0)

static NSURL *folder;
static int uploads, replacements, saves;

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
        imp_implementationWithBlock(^(id self, NSArray<NSURL *> *files) { revealed = files; }), "v@:@");
    class_replaceMethod(object_getClass(NSOpenPanel.class), @selector(openPanel),
                        imp_implementationWithBlock(^id(id cls){ return [UploadPicker new]; }), "@@:");
    class_replaceMethod(NSClassFromString(@"VeinTransfers"), @selector(chooseDestinationForName:source:completion:),
        imp_implementationWithBlock(^(id self, NSString *name, NSString *source, void (^done)(NSURL *)) {
            Check([source isEqual:[base.absoluteString substringToIndex:base.absoluteString.length - 1]]);
            Check([name isEqual:@"report.bin"] || [name isEqual:@"slow.bin"] || [name isEqual:@"new.bin"]);
            saves++;
            done([folder URLByAppendingPathComponent:name]);
        }), "v@:@@@?");
    class_replaceMethod(NSClassFromString(@"VeinTransfers"), @selector(confirmReplacement:completion:),
        imp_implementationWithBlock(^(id self, NSURL *file, void (^done)(BOOL)) {
            Check([file.path isEqual:report.path]);
            Check([[NSData dataWithContentsOfURL:report] isEqual:old]);
            done(++replacements == 2);
        }), "v@:@@?");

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
    Await(items.count == 2 && replacements == 1);
    Check([[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Cancelled"]);
    Check(Clean() && [[NSData dataWithContentsOfURL:report] isEqual:old]);

    [source loadRequest:[NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"retry"]]];
    Await(items.count == 3);
    id item = items.lastObject;
    Await([[item valueForKeyPath:@"title.stringValue"] containsString:@"Failed"]);
    Check(Clean() && replacements == 1 && saves == 3);
    Check([[NSData dataWithContentsOfURL:report] isEqual:old]);
    [tabs closeWebView:source];
    Await(browser.webView == view);
    Check([[item valueForKeyPath:@"button.title"] isEqual:@"Retry"]);
    [[item valueForKey:@"button"] performClick:nil];
    Await(replacements == 2 && [[item valueForKeyPath:@"title.stringValue"] containsString:@"Completed"]);
    Check([[item valueForKeyPath:@"button.title"] isEqual:@"Show in Finder"]);
    NSMutableData *expected = [NSMutableData dataWithLength:256 * 1024];
    for (NSUInteger i = 0; i < expected.length; i++) ((uint8_t *)expected.mutableBytes)[i] = (uint8_t)i;
    Check(Clean() && [[NSData dataWithContentsOfURL:report] isEqual:expected]);
    [tabs openRequest:[NSURLRequest requestWithURL:[base URLByAppendingPathComponent:@"new"]] background:NO];
    Await(items.count == 4 && [[items.lastObject valueForKeyPath:@"title.stringValue"] containsString:@"Completed"]);
    NSURL *fresh = [folder URLByAppendingPathComponent:@"new.bin"];
    Check(Clean() && [[NSData dataWithContentsOfURL:fresh] isEqual:expected]);
    Check(replacements == 2 && !revealed);
    NSButton *reveal = [items.lastObject valueForKey:@"button"];
    Await(!NSIsEmptyRect(reveal.visibleRect));
    [reveal performClick:nil];
    Check(revealed.count == 1 && [revealed.firstObject.path isEqual:fresh.path]);
    VeinTestPass(browser);
}
