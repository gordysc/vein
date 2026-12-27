#import "TestApp.h"
#import "Profile.h"
#import "Search.h"
#import <objc/runtime.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Search check failed on line %d\n", __LINE__); exit(1); \
} } while (0)

// Intercept the WebKit boundary for this disposable process. Never call
// through, even for an unexpected URL. A failed load must not trigger search.
static NSMutableArray<NSString *> *requests;
static WKNavigation *CaptureRequest(WKWebView *view, SEL action, NSURLRequest *request) {
    [requests addObject:request.URL.absoluteString];
    return nil;
}

static NSTextView *Edit(VeinBrowser *browser, NSString *text) {
    [browser focusAddress];
    NSTextView *editor = (NSTextView *)browser.addressField.currentEditor;
    CHECK(editor);
    [editor selectAll:nil];
    [editor insertText:text replacementRange:editor.selectedRange];
    return editor;
}

static void Choose(NSPopUpButton *picker, NSString *identifier) {
    [picker selectItemAtIndex:[picker indexOfItemWithRepresentedObject:identifier]];
    CHECK([picker sendAction:picker.action to:picker.target]);
    CHECK([VeinSearch.providerIdentifier isEqual:identifier]);
}

void VeinTest(VeinBrowser *browser) {
    requests = [NSMutableArray new];
    Method load = class_getInstanceMethod(WKWebView.class, @selector(loadRequest:));
    CHECK(load);
    method_setImplementation(load, (IMP)CaptureRequest);

    NSPopUpButton *picker = nil;
    for (NSView *view in browser.trailingControls.arrangedSubviews) {
        if ([view isKindOfClass:NSPopUpButton.class] && [view.accessibilityLabel isEqual:@"Web search provider"]) {
            picker = (NSPopUpButton *)view;
        }
    }
    CHECK(picker);
    NSString *phase = NSProcessInfo.processInfo.environment[@"VEIN_SEARCH_PHASE"];
    if ([phase isEqual:@"restart"]) {
        CHECK([picker.selectedItem.representedObject isEqual:@"off"]);
        CHECK([browser.addressField.placeholderString isEqual:@"Enter an address"]);
        [Edit(browser, @"still private") doCommandBySelector:@selector(insertNewline:)];
        CHECK(requests.count == 0);
        CHECK(browser.addressField.currentEditor);
        CHECK([browser.addressField.stringValue isEqual:@"still private"]);
        BOOL visible = NO;
        for (NSView *view in browser.topRows.arrangedSubviews) {
            if ([view isKindOfClass:NSTextField.class] && !view.hidden &&
                [((NSTextField *)view).stringValue containsString:@"Web search is off"]) visible = YES;
        }
        CHECK(visible);
        VeinTestPass(browser);
        return;
    }

    CHECK([phase isEqual:@"first"]);
    CHECK([picker.title isEqual:@"Google"]);
    CHECK([browser.addressField.placeholderString containsString:@"Search Google"]);
    NSTextView *editor = Edit(browser, @"never send");
    NSPasteboard *pasteboard = [NSPasteboard pasteboardWithUniqueName];
    CHECK([pasteboard writeObjects:@[@" pasted text"]]);
    CHECK([editor readSelectionFromPasteboard:pasteboard]);
    [pasteboard releaseGlobally];
    CHECK([editor.string containsString:@"pasted text"]);
    [editor doCommandBySelector:@selector(cancelOperation:)];
    CHECK(requests.count == 0);

    [Edit(browser, @"C++ & 雪") doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == 1);
    CHECK([requests.lastObject isEqual:@"https://www.google.com/search?q=C%2B%2B%20%26%20%E9%9B%AA"]);
    Choose(picker, @"duckduckgo");
    CHECK([browser.addressField.placeholderString containsString:@"Search DuckDuckGo"]);
    [Edit(browser, @"two words") doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == 2);
    CHECK([requests.lastObject isEqual:@"https://duckduckgo.com/?q=two%20words"]);
    [Edit(browser, @"localhost:8080") doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == 3);
    CHECK([requests.lastObject isEqual:@"https://localhost:8080"]);
    [Edit(browser, @"file:///private") doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == 3);

    NSError *error = nil;
    CHECK(![VeinSearch setProviderIdentifier:@"unknown" error:&error] && error);
    CHECK([VeinSearch.providerIdentifier isEqual:@"duckduckgo"]);
    CHECK([VeinProfile setObject:@"unknown" forKey:@"search.provider" error:NULL]);
    error = nil;
    CHECK([[VeinSearch providerIdentifierWithError:&error] isEqual:@"off"] && error);
    [Edit(browser, @"stale selection") doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == 3);
    CHECK([picker.selectedItem.representedObject isEqual:@"off"]);
    CHECK([VeinSearch setProviderIdentifier:@"google" error:NULL]);
    CHECK([picker.title isEqual:@"Google"]);
    Choose(picker, @"off");
    VeinTestPass(browser);
}
