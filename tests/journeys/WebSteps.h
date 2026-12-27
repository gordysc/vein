#import "Steps.h"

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
