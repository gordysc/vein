#import "TestApp.h"
#import "Tabs.h"

static void check(BOOL ok, NSString *message) {
    if (!ok) {
        fprintf(stderr, "Media: %s\n", message.UTF8String);
        exit(1);
    }
}

static void until(NSString *step, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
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

static void activate(WKWebView *view) {
    NSPoint point = [view convertPoint:NSMakePoint(40, 24) toView:nil];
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

static void enter(WKWebView *view) {
    evaluate(view, @"action = () => movie.requestFullscreen(); true");
    activate(view);
    until(@"enter full screen", ^BOOL{ return view.fullscreenState == WKFullscreenStateInFullscreen; });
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
               !exitButton(view) && browser.webView.window == browser.window;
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

    activate(view);
    until(@"play audio", ^BOOL{ return evaluate(view, @"sound.currentTime > 0 && !sound.paused"); });
    NSStackView *strip = [tabs accessoriesForWebView:view];
    __block NSButton *speaker;
    until(@"playing tab indicator", ^BOOL{
        for (NSButton *button in strip.arrangedSubviews) {
            if ([button.accessibilityLabel isEqual:@"Mute Tab"] && !button.hidden) speaker = button;
        }
        return speaker != nil;
    });
    check(!NSIsEmptyRect(speaker.visibleRect) && speaker.window == browser.window, @"visible speaker");
    check(evaluate(view, @"!window.webkit?.messageHandlers?.veinMedia && !window.veinSetMuted"),
          @"isolated media bridge");
    WKWebView *other = [tabs openRequest:nil background:NO];
    [speaker performClick:nil];
    until(@"mute background tab", ^BOOL{
        return evaluate(view, @"sound.muted && !sound.paused") && [speaker.accessibilityLabel isEqual:@"Unmute Tab"];
    });
    check(browser.webView == other, @"mute without selecting");
    evaluate(view, @"sound.muted = false; true");
    until(@"keep tab muted on page volume changes", ^BOOL{ return evaluate(view, @"sound.muted"); });
    [speaker performClick:nil];
    until(@"restore only tab-muted audio", ^BOOL{ return evaluate(view, @"!sound.muted && silent.muted"); });
    [tabs selectWebView:view];
    evaluate(view, @"sound.pause(); sound.currentTime = 2; true");
    until(@"pause and seek audio", ^BOOL{
        return speaker.hidden && evaluate(view, @"sound.paused && !sound.seeking && sound.currentTime >= 1.9");
    });
    evaluate(view, @"action = () => movie.play(); true");
    activate(view);
    until(@"play video", ^BOOL{ return evaluate(view, @"movie.currentTime > 0 && movie.videoWidth == 64"); });
    check(speaker.hidden, @"video without an audio track stays quiet");
    evaluate(view, @"movie.pause(); movie.currentTime = 2; true");
    until(@"pause and seek video", ^BOOL{
        return evaluate(view, @"movie.paused && !movie.seeking && movie.currentTime >= 1.9");
    });

    enter(view);
    [NSApp sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber context:nil
        characters:@"\e" charactersIgnoringModifiers:@"\e" isARepeat:NO keyCode:53]];
    restored(view, browser);
    enter(view);
    [exitButton(view) performClick:nil];
    restored(view, browser);
    enter(view);
    [tabs selectWebView:other];
    restored(view, browser);
    check(!view.window, @"hidden tab remains detached");
    until(@"document exited", ^BOOL{ return evaluate(view, @"!document.fullscreenElement"); });
    [tabs selectWebView:view];
    until(@"visible again", ^BOOL{ return evaluate(view, @"document.visibilityState === 'visible'"); });
    enter(view);
    [view loadRequest:[NSURLRequest requestWithURL:[url URLByAppendingPathComponent:@"next"]]];
    restored(view, browser);
    until(@"navigate", ^BOOL{ return [view.URL.path isEqual:@"/next"] && !view.loading; });
    activate(view);
    until(@"resume sound on new page", ^BOOL{ return !speaker.hidden && evaluate(view, @"!sound.paused"); });
    [speaker performClick:nil];
    until(@"mute before reload", ^BOOL{ return evaluate(view, @"sound.muted"); });
    [view reload];
    until(@"keep mute on reload", ^BOOL{
        return !view.loading && evaluate(view, @"sound.muted && sound.paused");
    });
    [speaker performClick:nil];
    until(@"unmute after reload", ^BOOL{ return evaluate(view, @"!sound.muted && silent.muted"); });
    activate(view);
    until(@"playing before close", ^BOOL{ return !speaker.hidden && evaluate(view, @"!sound.paused"); });
    enter(view);
    [tabs closeWebView:view];
    restored(view, browser);
    check(browser.webView == other && !view.window, @"restore surviving tab");
    until(@"stop audio on close", ^BOOL{ return evaluate(view, @"sound.paused"); });
    VeinTestPass(browser);
}
