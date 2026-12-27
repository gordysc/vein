#import "TestApp.h"
#import "Profile.h"
#import "Search.h"
#import <objc/runtime.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "Search check failed on line %d\n", __LINE__); exit(1); \
} } while (0)

// Intercept the WebKit boundary for this disposable process. Never call
// through, even for an unexpected URL. Simulate one accepted load locally.
static NSMutableArray<NSString *> *requests;
static BOOL acceptLoad;
static WKNavigation *CaptureRequest(WKWebView *view, SEL action, NSURLRequest *request) {
    [requests addObject:request.URL.absoluteString];
    return acceptLoad ? [view loadHTMLString:@"<title>Search fixture</title>" baseURL:nil] : nil;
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

static void CheckRejection(VeinBrowser *browser, NSString *input, NSString *message) {
    NSUInteger before = requests.count;
    [Edit(browser, input) doCommandBySelector:@selector(insertNewline:)];
    CHECK(requests.count == before);
    CHECK([browser.addressField.currentEditor.string isEqual:input]);
    for (NSView *view in browser.topRows.arrangedSubviews) {
        if ([view isKindOfClass:NSTextField.class] && !view.hidden &&
            [((NSTextField *)view).stringValue containsString:message]) return;
    }
    CHECK(NO);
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
    for (NSString *input in @[@"file:///private", @"https://", @"javascript:alert(1)", @"TypeError: x"]) {
        CheckRejection(browser, input, @"can’t open");
    }
    NSString *phase = NSProcessInfo.processInfo.environment[@"VEIN_SEARCH_PHASE"];
    if ([phase isEqual:@"restart"]) {
        CHECK([picker.selectedItem.representedObject isEqual:@"off"]);
        CHECK([browser.addressField.placeholderString isEqual:@"Enter an address"]);
        CheckRejection(browser, @"still private", @"Web search is off");
        CHECK([browser.window makeFirstResponder:picker]);
        // Let navigation resync the address after editing ends.
        dispatch_async(dispatch_get_main_queue(), ^{
            Choose(picker, @"duckduckgo");
            // A page update must not replace the restored edit with the page URL.
            VeinNavigation *navigation = [browser featureOfClass:VeinNavigation.class];
            [navigation didShowWebView:browser.webView];
            CHECK([browser.addressField.currentEditor.string isEqual:@"still private"]);
            CHECK(requests.count == 0);
            acceptLoad = YES;
            [browser.addressField.currentEditor doCommandBySelector:@selector(insertNewline:)];
            CHECK(requests.count == 1);
            CHECK([requests.lastObject isEqual:@"https://duckduckgo.com/?q=still%20private"]);
            CHECK(!browser.addressField.currentEditor);
            VeinTestPass(browser);
        });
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

    NSError *error = nil;
    CHECK(![VeinSearch setProviderIdentifier:@"unknown" error:&error] && error);
    CHECK([VeinSearch.providerIdentifier isEqual:@"duckduckgo"]);
    CHECK([VeinProfile setObject:@"unknown" forKey:@"search.provider" error:NULL]);
    error = nil;
    CHECK([[VeinSearch providerIdentifierWithError:&error] isEqual:@"off"] && error);
    CheckRejection(browser, @"stale selection", @"Search settings changed");
    CHECK([picker.selectedItem.representedObject isEqual:@"off"]);
    CHECK([VeinSearch setProviderIdentifier:@"google" error:NULL]);
    CHECK([picker.title isEqual:@"Google"]);
    Choose(picker, @"off");
    VeinTestPass(browser);
}
