#import <WebKit/WebKit.h>
#import <objc/runtime.h>

// Simulate a WebKit getter in this disposable test process. WebKit still
// owns the real document, navigation and history list.
static void WithReportedValue(id object, SEL selector, id value, void (^body)(void)) {
    Method getter = class_getInstanceMethod([object class], selector);
    id (*original)(id, SEL) = (void *)method_getImplementation(getter);
    IMP replacement = imp_implementationWithBlock(^id(id receiver) {
        return receiver == object ? value : original(receiver, selector);
    });
    method_setImplementation(getter, replacement);
    @try {
        body();
    } @finally {
        method_setImplementation(getter, (IMP)original);
        imp_removeBlock(replacement);
    }
}

static void WithHistoryCursor(WKBackForwardList *list, WKBackForwardListItem *item, void (^body)(void)) {
    WithReportedValue(list, @selector(currentItem), item, body);
}
