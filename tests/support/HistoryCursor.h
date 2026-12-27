#import <WebKit/WebKit.h>
#import <objc/runtime.h>

// Expose one specific cursor to the app in this disposable test process.
// WebKit still owns the real document, navigation and history list.
static void WithHistoryCursor(WKBackForwardList *list, WKBackForwardListItem *item, void (^body)(void)) {
    Method getter = class_getInstanceMethod(list.class, @selector(currentItem));
    id (*original)(id, SEL) = (void *)method_getImplementation(getter);
    IMP replacement = imp_implementationWithBlock(^id(WKBackForwardList *receiver) {
        return receiver == list ? item : original(receiver, @selector(currentItem));
    });
    method_setImplementation(getter, replacement);
    @try {
        body();
    } @finally {
        method_setImplementation(getter, (IMP)original);
        imp_removeBlock(replacement);
    }
}
