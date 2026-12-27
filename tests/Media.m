#import "TestApp.h"
#import "Tabs.h"

static const char *stage = "playback";

static void check(BOOL ok, NSString *message) {
    if (!ok) {
        fprintf(stderr, "Media failure %s\n", stage);
        fprintf(stderr, "Media: %s\n", message.UTF8String);
        exit(1);
    }
}

static void until(NSString *step, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10];
    while (!ready()) {
        check(deadline.timeIntervalSinceNow > 0, step);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.025]];
    }
}

static BOOL evaluate(WKWebView *view, NSString *expression) {
    __block BOOL done = NO, result = NO;
    [view evaluateJavaScript:expression completionHandler:^(id value, NSError *error) {
        check(!error, expression);
        result = [value boolValue];
        done = YES;
    }];
    until(expression, ^{ return done; });
    return result;
}

static void click(WKWebView *view, CGFloat y) {
    NSPoint point = [view convertPoint:NSMakePoint(40, y) toView:nil];
    for (NSEventType type = NSEventTypeLeftMouseDown; type <= NSEventTypeLeftMouseUp; type++) {
        NSEvent *event = [NSEvent mouseEventWithType:type location:point modifierFlags:0
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber
            context:nil eventNumber:1 clickCount:1 pressure:1];
        NSView *hit = [view hitTest:[view.superview convertPoint:point fromView:nil]];
        if (type == NSEventTypeLeftMouseDown) [hit mouseDown:event];
        else [hit mouseUp:event];
    }
}

static NSButton *exitButton(WKWebView *view) {
    for (NSView *child in view.window.contentView.subviews) {
        if ([child isKindOfClass:NSButton.class] && [((NSButton *)child).title containsString:@"Exit Full Screen"])
            return (NSButton *)child;
    }
    return nil;
}

static NSButton *cancelButton(NSView *root) {
    if ([root isKindOfClass:NSButton.class] && [((NSButton *)root).title isEqual:@"Cancel"]) return (NSButton *)root;
    for (NSView *child in root.subviews) {
        NSButton *button = cancelButton(child);
        if (button) return button;
    }
    return nil;
}

static void showVideo(WKWebView *view) {
    // After a tab switch, AppKit can report the window visible before
    // WebKit renders the selected document again. Wait for its first frame
    // before sending another click, including after a blocked page recovers.
    [view.window orderFrontRegardless];
    evaluate(view, @"window.frameReady = false; requestAnimationFrame(() => window.frameReady = true); true");
    until(@"visible video document", ^BOOL{
        if (!(view.window.occlusionState & NSWindowOcclusionStateVisible)) {
            [view.window orderFrontRegardless];
            return NO;
        }
        return evaluate(view, @"window.frameReady && !document.hidden && !document.fullscreenElement") &&
               (view.window.occlusionState & NSWindowOcclusionStateVisible);
    });
}

static void enter(WKWebView *view) {
    showVideo(view);
    click(view, 74);
    until(@"enter full screen", ^BOOL{ return view.fullscreenState == WKFullscreenStateInFullscreen; });
    [view.window.contentView layoutSubtreeIfNeeded];
    NSButton *button = exitButton(view);
    NSPoint center = NSMakePoint(NSMidX(button.frame), NSMidY(button.frame));
    NSView *host = view.window.contentView;
    NSView *target = [host hitTest:[host convertPoint:center toView:host.superview]];

    check(target == button && !NSIsEmptyRect(button.visibleRect), @"exit button can be clicked");
    check([button.title containsString:@"http://127.0.0.1:"] && button.window == view.window,
          @"native site and exit control");
}

static void restored(WKWebView *view, VeinBrowser *browser) {
    until(@"return to browser", ^BOOL{
        return view.fullscreenState == WKFullscreenStateNotInFullscreen &&
               !exitButton(view) && browser.webView.window == browser.window &&
               (view == browser.webView || !view.window);
    });
}

void VeinTest(VeinBrowser *browser) {
    VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
    WKWebView *view = browser.webView;
    NSURL *url = [NSURL URLWithString:NSProcessInfo.processInfo.environment[@"VEIN_MEDIA_URL"]];
    check([url.host isEqual:@"127.0.0.1"], @"loopback fixture only");
    until(@"start page", ^BOOL{ return !view.loading && [browser isStartPage:view.URL]; });
    [view loadRequest:[NSURLRequest requestWithURL:url]];
    until(@"load sample", ^BOOL{ return [view.title isEqualToString:@"Media test"] && !view.loading; });
    until(@"reject autoplay, unsolicited full screen and unsupported format", ^BOOL{
        return evaluate(view, @"denied && blocked && sound.paused && bad.error !== null");
    });

    NSStackView *strip = [tabs accessoriesForWebView:view];
    check(strip.arrangedSubviews.count == 0, @"silent tab has no eager speaker control");

    click(view, 24);
    until(@"play audio", ^BOOL{ return evaluate(view, @"sound.currentTime > 0 && !sound.paused"); });
    __block NSButton *speaker;
    until(@"playing tab indicator", ^BOOL{
        for (NSButton *button in strip.arrangedSubviews) {
            if ([button.accessibilityLabel isEqual:@"Mute Tab"] && !button.hidden) speaker = button;
        }
        return speaker != nil;
    });
    check(!NSIsEmptyRect(speaker.visibleRect) && speaker.window == browser.window, @"visible speaker");
    check(evaluate(view, @"!window.webkit?.messageHandlers?.veinMedia"),
          @"isolated media bridge");
    WKWebView *other = [tabs openRequest:nil background:NO];
    check([tabs accessoriesForWebView:other].arrangedSubviews.count == 0,
          @"new silent tab does not attach a speaker control");
    NSRect frame = browser.window.frame;
    [browser.window setContentSize:browser.window.contentMinSize];
    WKWebView *extra = [tabs openRequest:nil background:YES];
    [tabs setPinned:YES forWebView:view];
    [browser.window.contentView layoutSubtreeIfNeeded];
    NSView *row = strip.superview.superview;
    check(NSWidth(row.visibleRect) < NSWidth(row.bounds), @"overflowing tab strip");
    check([tabs accessoriesForWebView:view] == strip && !NSIsEmptyRect(speaker.visibleRect),
          @"pinned tab keeps its speaker in a narrow window");
    [tabs closeWebViewWithoutConfirmation:extra];
    [speaker performClick:nil];
    until(@"mute background tab", ^BOOL{
        return evaluate(view, @"sound.muted && !sound.paused") && [speaker.accessibilityLabel isEqual:@"Unmute Tab"];
    });
    check(browser.webView == other, @"mute without selecting");
    VeinBrowser *destination = [VeinBrowser openRegularWindow];
    check([tabs moveWebView:view toBrowser:destination], @"move background player");
    check(speaker.window == destination.window && destination.webView == view &&
          [speaker.accessibilityLabel isEqual:@"Unmute Tab"], @"speaker follows muted player");
    [[destination featureOfClass:VeinTabs.class] setPinned:NO forWebView:view];
    check(!speaker.hidden && [speaker.accessibilityLabel isEqual:@"Unmute Tab"], @"unpin preserves mute");
    [browser.window setFrame:frame display:YES];
    evaluate(view, @"sound.muted = false; true");
    until(@"keep tab muted on page volume changes", ^BOOL{ return evaluate(view, @"sound.muted"); });
    [speaker performClick:nil];
    until(@"restore only tab-muted audio", ^BOOL{ return evaluate(view, @"!sound.muted && silent.muted"); });
    VeinTabs *moved = [destination featureOfClass:NSClassFromString(@"VeinTabs")];
    check([moved moveWebView:view toBrowser:browser], @"return playing tab");
    [destination.window close];
    check(speaker.window == browser.window && browser.webView == view, @"player survives old window close");
    evaluate(view, @"sound.pause(); sound.currentTime = 2; true");
    until(@"pause and seek audio", ^BOOL{
        return speaker.hidden && evaluate(view, @"sound.paused && !sound.seeking && sound.currentTime >= 1.9");
    });
    click(view, 120);
    until(@"playing in another origin's open shadow tree", ^BOOL{ return !speaker.hidden; });
    [speaker performClick:nil];
    until(@"mute embedded audio", ^BOOL{ return evaluate(view, @"frameState === 'muted'"); });
    [speaker performClick:nil];
    until(@"unmute embedded audio", ^BOOL{ return evaluate(view, @"frameState === 'unmuted'") && !speaker.hidden; });
    evaluate(view, @"child.remove(); true");
    until(@"forget removed frame", ^BOOL{ return speaker.hidden; });

    showVideo(view);
    evaluate(view, @"action = () => movie.play(); true");
    click(view, 24);
    until(@"play video", ^BOOL{ return evaluate(view, @"movie.currentTime > 0 && movie.videoWidth == 64"); });
    check(speaker.hidden, @"video without an audio track stays quiet");
    evaluate(view, @"movie.pause(); movie.currentTime = 2; true");
    until(@"pause and seek video", ^BOOL{
        if (!(view.window.occlusionState & NSWindowOcclusionStateVisible)) [view.window orderFrontRegardless];
        return evaluate(view, @"movie.paused && !movie.seeking && movie.currentTime >= 1.9");
    });

    stage = "escape";
    enter(view);
    check(![tabs moveWebView:view toBrowser:nil], @"cannot move a full-screen presentation");
    until(@"same-document history update", ^BOOL{ return [view.URL.fragment isEqual:@"watch"]; });
    check(view.fullscreenState == WKFullscreenStateInFullscreen, @"keep full screen on replaceState");
    [NSApp sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber context:nil
        characters:@"\e" charactersIgnoringModifiers:@"\e" isARepeat:NO keyCode:53]];
    restored(view, browser);
    until(@"exit gives no activation to reenter", ^BOOL{ return [view.title isEqual:@"Reentry denied"]; });
    stage = "button";
    enter(view);
    [exitButton(view) performClick:nil];
    restored(view, browser);
    stage = "switch";
    enter(view);
    [tabs selectWebView:other];
    restored(view, browser);
    check(browser.webView == other, @"switch away from full screen");
    until(@"document exited", ^BOOL{ return evaluate(view, @"!document.fullscreenElement"); });
    [tabs selectWebView:view];

    // An edited form requires a decision before provisional navigation.
    stage = "sheet";
    showVideo(view);
    evaluate(view, @"document.querySelector('input').style.cssText="
                    "'position:fixed;z-index:1;left:0;top:0;width:140px;height:40px'; true");
    click(view, 24);
    until(@"focus form", ^BOOL{ return evaluate(view, @"document.activeElement.tagName === 'INPUT'"); });
    [view.window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber context:nil
        characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7]];
    until(@"edit form", ^BOOL{ return evaluate(view, @"document.querySelector('input').value === 'x'"); });
    enter(view);
    evaluate(view, @"location.href='/next'; true");
    until(@"confirm navigation", ^BOOL{ return browser.window.attachedSheet != nil; });
    restored(view, browser);
    NSWindow *sheet = browser.window.attachedSheet;
    check(sheet.visible && browser.window.visible, @"navigation sheet remains available");
    until(@"cancel button", ^BOOL{ return cancelButton(sheet.contentView) != nil; });
    [cancelButton(sheet.contentView) performClick:nil];
    until(@"cancel navigation", ^BOOL{ return !sheet.visible && !browser.window.attachedSheet && !view.loading; });
    check(evaluate(view, @"document.querySelector('input').value === 'x'"), @"cancel preserves edited page");
    evaluate(view, @"document.querySelector('input').remove(); true");

    stage = "navigation";
    enter(view);
    [view loadRequest:[NSURLRequest requestWithURL:[url URLByAppendingPathComponent:@"next"]]];
    restored(view, browser);
    until(@"navigate", ^BOOL{ return [view.URL.path isEqual:@"/next"] && !view.loading; });
    click(view, 24);
    until(@"resume sound on new page", ^BOOL{ return !speaker.hidden && evaluate(view, @"!sound.paused"); });
    [speaker performClick:nil];
    until(@"mute before reload", ^BOOL{ return evaluate(view, @"sound.muted"); });
    [view reload];
    until(@"keep mute on reload", ^BOOL{
        return !view.loading && evaluate(view, @"sound.muted && sound.paused");
    });
    [speaker performClick:nil];
    until(@"unmute after reload", ^BOOL{ return evaluate(view, @"!sound.muted && silent.muted"); });
    [other loadRequest:[NSURLRequest requestWithURL:url]];
    until(@"second media page", ^BOOL{ return !other.loading && [other.title isEqual:@"Media test"]; });
    click(view, 24);
    until(@"playing before close", ^BOOL{ return !speaker.hidden && evaluate(view, @"!sound.paused"); });
    stage = "blocked";
    enter(view);
    // Block the content thread longer than the native exit deadline.
    __block BOOL responsive = NO;
    [view evaluateJavaScript:@"const until = performance.now() + 5000; while (performance.now() < until) {}"
           completionHandler:^(__unused id result, NSError *error) {
        check(!error, @"bounded script finished");
        responsive = YES;
    }];
    NSWindow *presentation = view.window;
    [exitButton(view) performClick:nil];
    until(@"browser accessible during blocked script", ^BOOL{
        return !presentation.visible && browser.window.visible && browser.addressField.window == browser.window;
    });
    check(!responsive && !exitButton(view), @"remove the blocked tab's exit control");
    stage = "second";
    [tabs selectWebView:other];
    enter(other);
    check(!responsive, @"second tab has its own exit before the first recovers");
    [exitButton(other) performClick:nil];
    restored(other, browser);
    stage = "recovery";
    until(@"page responsive", ^{ return responsive; });
    restored(view, browser);
    [tabs selectWebView:view];
    // The reloaded page retries on its first fullscreenchange after exit.
    // Wait natively. Even a read-only evaluation can activate that retry.
    until(@"blocked page cannot reenter on exit", ^BOOL{
        check(view.fullscreenState == WKFullscreenStateNotInFullscreen, @"automatic reentry");
        return [view.title isEqual:@"Reentry denied"];
    });
    stage = "close";
    enter(view);
    presentation = view.window;
    responsive = NO;
    [view evaluateJavaScript:@"const end = performance.now() + 1500; while (performance.now() < end) {}"
           completionHandler:^(__unused id result, NSError *error) {
        check(!error, @"closed tab script finished");
        responsive = YES;
    }];
    [tabs closeWebView:view];
    check(!presentation.visible && !responsive, @"closing immediately hides a blocked presentation");
    until(@"closed tab responsive", ^{ return responsive; });
    restored(view, browser);
    check(browser.webView == other && !view.window, @"restore surviving tab");
    until(@"stop audio on close", ^BOOL{ return evaluate(view, @"sound.paused"); });
    // Retain only the view while WebKit completes a delayed exit. Its
    // script message handler no longer keeps the window features alive.
    __weak id observer;
    responsive = NO;
    @autoreleasepool {
        VeinBrowser *closing = [VeinBrowser openRegularWindow];
        check([tabs moveWebView:other toBrowser:closing], @"move last player");
        observer = [closing featureOfClass:NSClassFromString(@"VeinMedia")];
        enter(other);
        [other evaluateJavaScript:@"{const end = performance.now() + 1500; while (performance.now() < end) {}}"
                completionHandler:^(__unused id result, NSError *error) {
            check(!error, @"window close script finished");
            responsive = YES;
        }];
        [closing.window close];
        check(!closing.webView && !responsive, @"close during a blocked transition");
    }
    check(observer != nil, @"keep the full-screen observer through teardown");
    until(@"closed window exits full screen", ^BOOL{
        return responsive && other.fullscreenState == WKFullscreenStateNotInFullscreen && !other.window;
    });
    VeinTestPass(browser);
}
