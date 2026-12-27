#import "TestApp.h"
#import "Private.h"
#import "Tabs.h"
#import <objc/runtime.h>

#define Check(condition) do { if (!(condition)) { fprintf(stderr, "Download close failed at line %d\n", __LINE__); exit(1); } } while (0)
#define Await(condition) do { NSDate *end = [NSDate dateWithTimeIntervalSinceNow:6]; while (!(condition)) { \
    Check(end.timeIntervalSinceNow > 0); \
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]]; \
} } while (0)

static NSURL *folder, *regularSite, *privateSite;
static NSURL *destination;

// Exercise the move veto without requiring the separate tab move feature.
@protocol MovePolicy
- (BOOL)canTransferWebView:(WKWebView *)view;
@end

@interface CloseVeto : NSObject <VeinFeature>
@property BOOL busy;
@end
@implementation CloseVeto
VEIN_FEATURE(CloseVeto)
- (instancetype)initWithBrowser:(VeinBrowser *)browser { return [super init]; }
- (BOOL)windowShouldClose { return !self.busy; }
@end

static NSArray *Items(VeinBrowser *browser) {
    return [[browser featureOfClass:NSClassFromString(@"VeinTransfers")] valueForKey:@"items"];
}

static BOOL Running(id item) {
    return [[[item valueForKey:@"download"] progress] completedUnitCount] > 0 &&
        [NSFileManager.defaultManager fileExistsAtPath:[item valueForKeyPath:@"stagingDirectory.path"]];
}

static id Download(VeinBrowser *browser, NSString *name) {
    destination = [folder URLByAppendingPathComponent:name];
    NSURL *site = browser.privateBrowsing ? privateSite : regularSite;
    NSString *path = [name isEqual:@"finish.bin"] || [name isEqual:@"fail.bin"]
        ? name.stringByDeletingPathExtension : @"slow";
    NSURLRequest *request = [NSURLRequest requestWithURL:[site URLByAppendingPathComponent:path]];
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    NSUInteger count = Items(browser).count;
    WKWebView *source = [tabs openRequest:request background:NO];
    Await(Items(browser).count == count + 1);
    id item = Items(browser).lastObject;
    Await(Running(item));
    [tabs closeWebView:source];
    Await(![tabs.webViews containsObject:source]);
    Check(Running(item));
    return item;
}

static NSButton *Button(NSView *view, NSString *title) {
    if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:title]) return (id)view;
    for (NSView *child in view.subviews) {
        NSButton *match = Button(child, title);
        if (match) return match;
    }
    return nil;
}

static void Choose(NSWindow *window, NSString *title) {
    Await(Button(window.attachedSheet.contentView, title));
    NSWindow *sheet = window.attachedSheet;
    [Button(sheet.contentView, title) performClick:nil];
    Await(window.attachedSheet != sheet);
}

static void CheckPrivacy(NSView *view) {
    if ([view isKindOfClass:NSTextField.class]) {
        NSString *text = [(NSTextField *)view stringValue];
        Check(![text containsString:@"private.bin"] &&
              ![text containsString:[@":" stringByAppendingString:privateSite.port.stringValue]]);
    }
    for (NSView *child in view.subviews) CheckPrivacy(child);
}

static id Script(WKWebView *view, NSString *script) {
    __block BOOL done = NO;
    __block id result;
    [view evaluateJavaScript:script completionHandler:^(id value, NSError *error) {
        Check(!error);
        result = value;
        done = YES;
    }];
    Await(done);
    return result;
}

// AppKit runs a modal loop while waiting for the quit decision.
static void Quit(VeinBrowser *browser, id regular, id private, BOOL discardEdits, BOOL stop) {
    __block int answered = 0;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
        NSWindow *sheet = browser.window.attachedSheet;
        if (!sheet) return;
        CheckPrivacy(sheet.contentView);
        Check((!regular || Running(regular)) && Running(private));
        if (regular && !answered && Button(sheet.contentView, @"Quit Vein")) {
            answered++;
            if (!discardEdits) [timer invalidate];
            [Button(sheet.contentView, discardEdits ? @"Quit Vein" : @"Cancel") performClick:nil];
        } else if (Button(sheet.contentView, @"Keep Downloading")) {
            Check(!regular || (answered == 1 && discardEdits));
            answered++;
            [timer invalidate];
            NSButton *button = Button(sheet.contentView, stop ? @"Cancel Downloads and Quit" : @"Keep Downloading");
            Check(button);
            if (stop) VeinTestMarkPassed();
            [button performClick:nil];
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    [NSApp terminate:nil];
    Await(answered == (discardEdits ? 2 : 1) && !browser.window.attachedSheet);
    Check(!stop && (!regular || Running(regular)) && Running(private));
}

static void Activate(VeinBrowser *browser) {
    [browser.window makeKeyAndOrderFront:nil];
    if (!browser.window.mainWindow) {
        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification object:browser.window];
    }
}

static void Edit(VeinBrowser *browser) {
    Activate(browser);
    WKWebView *editor = browser.webView;
    [editor loadRequest:[NSURLRequest requestWithURL:browser.privateBrowsing ? privateSite : regularSite]];
    Await(!editor.loading && [editor.title isEqual:@"Files"]);
    [browser.window makeFirstResponder:editor];
    Script(editor, @"document.body.innerHTML='<input id=draft>'; draft.focus()");
    [browser.window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:browser.window.windowNumber context:nil
        characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7]];
    Await([Script(editor, @"draft.value") isEqual:@"x"]);
}

static void CheckRetry(VeinBrowser *browser, id failed) {
    NSWindow *window = browser.window;
    Edit(browser);
    destination = [folder URLByAppendingPathComponent:@"fail.bin"];
    [[failed valueForKey:@"button"] performClick:nil];
    [window performClose:nil];
    Await(Button(window.attachedSheet.contentView, @"Close Window"));
    // The response arrives behind the edit warning. Defer its picker
    // through both sheets until the user chooses to keep the download.
    Check([NSData.data writeToURL:[folder URLByAppendingPathComponent:@"headers"] atomically:YES]);
    Await([failed valueForKey:@"deferredDestination"]);
    Choose(window, @"Close Window");
    Await(Button(window.attachedSheet.contentView, @"Keep Downloading"));
    Check([failed valueForKey:@"deferredDestination"]);
    Check(![failed valueForKey:@"destination"]);
    Choose(window, @"Keep Downloading");
    Await(Running(failed));
    Check([Script(browser.webView, @"draft.value") isEqual:@"x"]);
    [window performClose:nil];
    Choose(window, @"Close Window");
    Choose(window, @"Cancel Downloads and Close");
    Await(!window.visible);
    Check([[failed valueForKeyPath:@"title.stringValue"] containsString:@"Cancelled"]);
}

// Drive the delegate without the modal loop to inject late activity in
// another window. Intercept only AppKit's final reply for these vetoes.
static id CheckLateChanges(VeinBrowser *browser, VeinBrowser *privateWindow) {
    Method method = class_getInstanceMethod(NSApplication.class, @selector(replyToApplicationShouldTerminate:));
    __block int replies = 0;
    IMP original = method_setImplementation(method, imp_implementationWithBlock(^(id app, BOOL allow) {
        Check(!allow);
        replies++;
    }));
    Activate(privateWindow);
    Check([NSApp.delegate applicationShouldTerminate:NSApp] == NSTerminateLater);
    Await(Button(privateWindow.window.attachedSheet.contentView, @"Cancel Downloads and Quit"));
    Activate(browser);
    id regular = Download(browser, @"quit.bin");
    Choose(privateWindow.window, @"Cancel Downloads and Quit");
    Await(Button(browser.window.attachedSheet.contentView, @"Keep Downloading") ||
          Button(privateWindow.window.attachedSheet.contentView, @"Keep Downloading"));
    Choose(browser.window.attachedSheet ? browser.window : privateWindow.window, @"Keep Downloading");
    Await(replies == 1 && Running(regular));

    // A sheet already in front must not hide another window's warning.
    Activate(browser);
    NSAlert *busy = [NSAlert new];
    [busy addButtonWithTitle:@"Done"];
    [busy beginSheetModalForWindow:browser.window completionHandler:nil];
    Await(browser.window.attachedSheet);
    Check([NSApp.delegate applicationShouldTerminate:NSApp] == NSTerminateLater);
    Await(Button(privateWindow.window.attachedSheet.contentView, @"Cancel Downloads and Quit"));
    CloseVeto *veto = [browser featureOfClass:CloseVeto.class];
    veto.busy = YES;
    Choose(privateWindow.window, @"Cancel Downloads and Quit");
    Await(replies == 2 && Running(regular));
    veto.busy = NO;
    Choose(browser.window, @"Done");

    Activate(privateWindow);
    Check([NSApp.delegate applicationShouldTerminate:NSApp] == NSTerminateLater);
    Await(Button(privateWindow.window.attachedSheet.contentView, @"Cancel Downloads and Quit"));
    Edit(browser);
    Choose(privateWindow.window, @"Cancel Downloads and Quit");
    Await(replies == 3);
    Check(Running(regular) && [Script(browser.webView, @"draft.value") isEqual:@"x"]);
    method_setImplementation(method, original);
    return regular;
}

void VeinTest(VeinBrowser *browser) {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    regularSite = [NSURL URLWithString:env[@"VEIN_TRANSFER_URL"]];
    privateSite = [NSURL URLWithString:env[@"VEIN_PRIVATE_URL"]];
    Check([regularSite.host isEqual:@"127.0.0.1"] && [privateSite.host isEqual:@"127.0.0.1"]);
    folder = [NSURL fileURLWithPath:[env[@"VEIN_TRANSFER_TMP"] stringByAppendingPathComponent:@"test-files"]];
    Check([NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:NO attributes:nil error:nil]);
    // Only replace the destination picker. The downloads and close sheets are real.
    class_replaceMethod(NSClassFromString(@"VeinTransfers"), @selector(chooseDestinationForName:source:completion:),
        imp_implementationWithBlock(^(id owner, NSString *name, NSString *source, void (^done)(NSURL *)) {
            done(destination);
        }), "v@:@@@?");

    VeinBrowser *other = [VeinBrowser openRegularWindow];
    id slow = Download(other, @"close.bin");
    NSWindow *window = other.window;
    [window performClose:nil];
    Check(window.visible);
    Await(Button(window.attachedSheet.contentView, @"Keep Downloading"));
    NSWindow *sheet = window.attachedSheet;
    NSButton *keep = Button(sheet.contentView, @"Keep Downloading");
    Check(sheet.defaultButtonCell == keep.cell);
    id<MovePolicy> moves = [other featureOfClass:NSClassFromString(@"VeinTransfers")];
    Check(![moves canTransferWebView:other.webView]);
    Check(![window.delegate windowShouldClose:window]);
    Check([NSApp.delegate applicationShouldTerminate:NSApp] == NSTerminateCancel);
    Check(window.attachedSheet == sheet && window.sheets.count == 1 && Running(slow));
    [keep performClick:nil];
    Await(!window.attachedSheet && [moves canTransferWebView:other.webView]);
    Check(window.visible && Running(slow));

    VeinBrowser *privateWindow = [NSClassFromString(@"VeinPrivate") openWindow];
    id private = Download(privateWindow, @"private.bin");
    Check([[private valueForKeyPath:@"detail.stringValue"] containsString:privateSite.port.stringValue]);
    VeinBrowser *retryWindow = [NSClassFromString(@"VeinPrivate") openWindow];
    id failing = Download(retryWindow, @"fail.bin");
    [window makeKeyAndOrderFront:nil];
    id finishing = Download(other, @"finish.bin");
    Check(Items(other).count == 2 && Items(privateWindow).count == 1);
    CheckPrivacy(window.contentView);
    [window performClose:nil];
    Await(Button(window.attachedSheet.contentView, @"Cancel Downloads and Close"));
    CheckPrivacy(window.attachedSheet.contentView);
    Check([NSData.data writeToURL:[folder URLByAppendingPathComponent:@"release"] atomically:YES]);
    Await([[finishing valueForKeyPath:@"title.stringValue"] containsString:@"Completed"]);
    Await([[failing valueForKeyPath:@"title.stringValue"] containsString:@"Failed"]);
    Check(Running(slow) && Running(private));
    NSURL *stage = [slow valueForKey:@"stagingDirectory"];
    [Button(window.attachedSheet.contentView, @"Cancel Downloads and Close") performClick:nil];
    Await(!window.visible);
    Check(![NSFileManager.defaultManager fileExistsAtPath:stage.path] && Running(private));

    Activate(retryWindow);
    CheckRetry(retryWindow, failing);
    Activate(browser);
    // Even a private-only transfer needs protection when quitting from a regular window.
    Quit(browser, nil, private, NO, NO);
    id regular = CheckLateChanges(browser, privateWindow);
    Activate(browser);
    WKWebView *editor = browser.webView;
    [browser.window performClose:nil];
    Choose(browser.window, @"Cancel");
    Check(!browser.window.attachedSheet && Running(regular));
    [browser.window performClose:nil];
    Choose(browser.window, @"Close Window");
    Choose(browser.window, @"Keep Downloading");
    Check(Running(regular) && [Script(editor, @"draft.value") isEqual:@"x"]);

    for (int discard = 0; discard < 2; discard++) {
        Quit(browser, regular, private, discard, NO);
        Check(browser.webView == editor && [Script(editor, @"draft.value") isEqual:@"x"]);
        Check(privateWindow.window.visible && Items(privateWindow).lastObject == private);
        CheckPrivacy(browser.window.contentView);
    }
    Quit(browser, regular, private, YES, YES);
}
