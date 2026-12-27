#import "Steps.h"
#import "Tabs.h"
#import <objc/runtime.h>

static id evaluate(WKWebView *view, NSString *script) {
    __block BOOL done = NO;
    __block id result;
    [view evaluateJavaScript:script completionHandler:^(id value, NSError *error) {
        require(!error, "JavaScript evaluation failed");
        result = value;
        done = YES;
    }];
    waitFor(^BOOL{ return done; });
    return result;
}

// Send input only to this test window. No Accessibility grants or global events.
static void click(WKWebView *view, NSString *selector) {
    NSString *script = [NSString stringWithFormat:
        @"(() => { const r = document.querySelector('%@').getBoundingClientRect();"
         "return [r.x + r.width / 2, r.y + r.height / 2] })()", selector];
    NSArray *point = evaluate(view, script);
    NSPoint p = NSMakePoint([point[0] doubleValue], [point[1] doubleValue]);
    if (!view.flipped) p.y = NSHeight(view.bounds) - p.y;
    require(view.window && NSPointInRect(p, view.bounds), "control outside web view");
    // An inactive window can consume the first click just to become active.
    NSView *hit = [view hitTest:[view convertPoint:p toView:view.superview]];
    require(hit != nil, "control has no mouse target");
    p = [view convertPoint:p toView:nil];
    for (int i = 0; i < 2; i++) {
        NSEvent *event = [NSEvent mouseEventWithType:i ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown
            location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:view.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
        if (event.type == NSEventTypeLeftMouseDown) [hit mouseDown:event];
        else [hit mouseUp:event];
    }
}

static void typeDemo(WKWebView *view) {
    const unsigned short codes[] = {2, 14, 46, 31}; // D E M O
    for (int i = 0; i < 4; i++) {
        NSString *key = [@"demo" substringWithRange:NSMakeRange(i, 1)];
        for (int up = 0; up < 2; up++) {
            NSEvent *event = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown
                location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                windowNumber:view.window.windowNumber context:nil characters:key
                charactersIgnoringModifiers:key isARepeat:NO keyCode:codes[i]];
            [view.window sendEvent:event];
        }
    }
}

static void download(WKWebView *view) {
    // Replace only the destination picker in this process. WebKit and Vein
    // still have to handle the attachment, session cookie and file write.
    Class transfers = NSClassFromString(@"VeinTransfers");
    SEL picker = NSSelectorFromString(@"chooseDestinationForName:source:completion:");
    Method method = class_getInstanceMethod(transfers, picker);
    require(method != NULL, "missing Vein download picker");
    NSURL *file = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"vein-report.csv"]];
    require(![NSFileManager.defaultManager fileExistsAtPath:file.path], "destination already exists");
    method_setImplementation(method, imp_implementationWithBlock(
        ^(__unused id receiver, NSString *name, __unused NSString *source, void (^complete)(NSURL *)) {
            require([name isEqual:@"vein-report.csv"], "unexpected filename");
            complete(file);
        }));
    click(view, @"#save");
    NSData *expected = [@"item,count\nnotebook,3\n" dataUsingEncoding:NSUTF8StringEncoding];
    waitFor(^BOOL{ return [[NSData dataWithContentsOfURL:file] isEqual:expected]; });
}

void VeinTest(VeinBrowser *browser) {
    begin(@"load the start page");
    WKWebView *desk = startPage(browser);

    begin(@"redirect to sign-in");
    [desk loadRequest:[NSURLRequest requestWithURL:site(@"DESK_PORT", @"/")]];
    loaded(desk, site(@"DESK_PORT", @"/signin"), @"Sign in");
    require([evaluate(desk, @"localStorage.site") isEqual:@"desk"], "missing first origin marker");

    begin(@"user gesture opens a second origin");
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    require(tabs.webViews.count == 1, "expected one tab");
    click(desk, @"#login");
    waitFor(^BOOL{ return tabs.webViews.count == 2 && browser.webView && browser.webView != desk; });
    WKWebView *popup = browser.webView;
    loaded(popup, site(@"IDENTITY_PORT", @"/"), @"Identity");
    require([evaluate(popup, @"localStorage.site") isEqual:@"identity"], "storage leaked across ports");

    begin(@"keyboard input and approval");
    click(popup, @"input");
    waitFor(^BOOL{ return [evaluate(popup, @"document.activeElement.matches('input')") boolValue]; });
    typeDemo(popup);
    waitFor(^BOOL{ return [evaluate(popup, @"document.querySelector('input').value") isEqual:@"demo"]; });
    click(popup, @"button");

    begin(@"popup closes and authenticated form redirects to desk");
    waitFor(^BOOL{ return tabs.webViews.count == 1 && browser.webView == desk; });
    loaded(desk, site(@"DESK_PORT", @"/desk/"), @"Desk");
    require([evaluate(desk, @"localStorage.site") isEqual:@"desk"], "first origin overwritten");

    begin(@"authenticated JavaScript inventory and CSS grid");
    waitFor(^BOOL{ return [evaluate(desk, @"document.querySelectorAll('#items span').length === 2") boolValue]; });
    require([evaluate(desk,
        @"(() => { const [a,b] = document.querySelectorAll('#items span');"
         "return a.innerText === 'notebook' && b.innerText === '3' &&"
         "a.offsetTop === b.offsetTop && b.offsetLeft - a.offsetLeft === 150 })()") boolValue],
         "incorrect row or layout");

    begin(@"play silent WAV to completion");
    click(desk, @"#play");
    waitFor(^BOOL{ return [evaluate(desk, @"document.querySelector('audio').ended") boolValue]; });

    begin(@"same-document navigation and scrolling");
    evaluate(desk, @"window.beforeJump = true");
    click(desk, @"#jump");
    waitFor(^BOOL{ return [desk.URL.fragment isEqual:@"report"] &&
        [evaluate(desk, @"window.beforeJump && scrollY > 0 && document.querySelector('#save').getBoundingClientRect().bottom <= innerHeight") boolValue]; });

    begin(@"download report and compare bytes");
    download(desk);
    require(browser.webView == desk && desk.window && !desk.hidden, "download obscured the desk");

    begin(@"reveal sign-out after the download shelf resizes the page");
    // AppKit can shrink the view before WebKit reflows the report section.
    [desk.window.contentView layoutSubtreeIfNeeded];
    waitFor(^BOOL{
        NSNumber *height = evaluate(desk,
            @"document.querySelector('form button').scrollIntoView({block:'nearest'}); innerHeight");
        return fabs(height.doubleValue - NSHeight(desk.bounds)) <= 1;
    });

    begin(@"sign out and check access is revoked");
    click(desk, @"form button");
    loaded(desk, site(@"DESK_PORT", @"/signed-out"), @"Signed out");
    evaluate(desk, @"void fetch('/desk/items').then(r => {"
                    "window.probeCookie = r.headers.get('X-Desk-Cookie');"
                    "window.probeStatus = r.status })");
    waitFor(^BOOL{ return [evaluate(desk, @"window.probeStatus !== undefined") boolValue]; });
    require([evaluate(desk, @"window.probeStatus === 403") boolValue], "inventory still accessible");
    require([evaluate(desk, @"window.probeCookie === 'absent'") boolValue], "session cookie survived logout");
    begin(@"close the test window");
    VeinTestPass(browser);
}
