#import "TestApp.h"
#import "History.h"
#import "Profile.h"
#import "Tabs.h"

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "History assertion %d\n", __LINE__); exit(1); } } while (0)

static NSURL *URL(NSString *path) {
    NSString *base = NSProcessInfo.processInfo.environment[@"HISTORY_URL"];
    CHECK([base hasPrefix:@"http://127.0.0.1:"]);
    return [NSURL URLWithString:[base stringByAppendingString:path]];
}

static NSArray *Visits(void) {
    NSError *error = nil;
    NSArray *visits = [NSClassFromString(@"VeinProfile") objectForKey:@"history.visits" error:&error];
    CHECK(!error);
    return visits;
}

static id Find(NSView *view, Class cls, NSString *title) {
    if ([view isKindOfClass:cls] && (!title || [[(NSButton *)view title] isEqual:title])) return view;
    for (NSView *child in view.subviews) {
        id match = Find(child, cls, title);
        if (match) return match;
    }
    return nil;
}

static void Search(NSSearchField *search, NSString *query) {
    search.stringValue = query;
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:search];
}

static void Click(NSView *content, NSString *title) {
    NSButton *button = Find(content, NSButton.class, title);
    CHECK(button.enabled);
    [button performClick:nil];
}

static void CheckSheet(VeinBrowser *browser, BOOL restart) {
    Class profile = NSClassFromString(@"VeinProfile");
    NSArray *bookmarks = @[@{@"url": URL(@"article").absoluteString, @"title": @"Saved"}];
    NSString *key = @"bookmarks.items.v1";
    if (!restart) CHECK([profile setObject:bookmarks forKey:key error:NULL]);
    CHECK([[profile objectForKey:key error:NULL] isEqual:bookmarks]);

    NSMenu *menu = [NSApp.mainMenu itemWithTitle:@"History"].submenu;
    NSMenuItem *item = [menu itemWithTitle:@"Show All History"];
    CHECK(item && [NSApp sendAction:item.action to:item.target from:item]);
    NSView *content = browser.window.attachedSheet.contentView;
    NSTableView *table = Find(content, NSTableView.class, nil);
    NSSearchField *search = Find(content, NSSearchField.class, nil);
    [content layoutSubtreeIfNeeded];
    CHECK(search && table.visibleRect.size.height > table.rowHeight && table.numberOfRows == (restart ? 2 : 3));
    CHECK([[table.dataSource tableView:table objectValueForTableColumn:table.tableColumns[0] row:0]
        isEqual:@"background"]);
    CHECK([[table.dataSource tableView:table objectValueForTableColumn:table.tableColumns[1] row:0]
        isEqual:URL(@"background").absoluteString]);
    CHECK([[table.dataSource tableView:table objectValueForTableColumn:table.tableColumns[2] row:0] length]);

    Search(search, @"CaFe 2");
    CHECK(table.numberOfRows == (restart ? 0 : 1));
    if (!restart) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        Click(content, @"Delete Visit");
        CHECK(table.numberOfRows == 0);
    }
    Search(search, @"/ARTic");
    CHECK(table.numberOfRows == 1);
    CHECK([[table.dataSource tableView:table objectValueForTableColumn:table.tableColumns[0] row:0]
        isEqual:@"Café 1"]);
    CHECK(Visits().count == 2 && [[profile objectForKey:key error:NULL] isEqual:bookmarks]);
    if (restart) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        Click(content, @"Open");
    } else {
        Click(content, @"Done");
    }
}

static void Wait(int line, BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!ready()) {
        if (deadline.timeIntervalSinceNow < 0) {
            fprintf(stderr, "History timed out at line %d\n", line);
            exit(1);
        }
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}
#define WAIT(condition) Wait(__LINE__, ^BOOL { return (condition); })

void VeinTest(VeinBrowser *browser) {
    WKWebView *view = browser.webView;
    WAIT(!view.loading && [browser isStartPage:view.URL]);
    if ([NSProcessInfo.processInfo.environment[@"HISTORY_PHASE"] isEqual:@"restart"]) {
        CheckSheet(browser, YES);
        WAIT(!view.loading && Visits().count == 3 && [Visits().lastObject[@"title"] isEqual:@"Café 3"]);
        CHECK([view.URL isEqual:URL(@"article")]);

        Class history = NSClassFromString(@"VeinHistory");
        [[browser featureOfClass:history] showHistory:nil];
        NSView *content = browser.window.attachedSheet.contentView;
        NSTableView *table = Find(content, NSTableView.class, nil);
        CHECK(table.numberOfRows == 3);
        CHECK([history clearHistoryWithError:NULL]);
        CHECK(table.numberOfRows == 0 && !Visits());
        CHECK([NSClassFromString(@"VeinProfile") objectForKey:@"bookmarks.items.v1" error:NULL]);
        Click(content, @"Done");
    } else {
        CHECK(!Visits().count);
        NSURLComponents *components = [NSURLComponents componentsWithURL:URL(@"userinfo") resolvingAgainstBaseURL:NO];
        components.user = @"placeholder";
        [view loadRequest:[NSURLRequest requestWithURL:components.URL]];
        WAIT(!view.loading && Visits().count == 1);
        CHECK([Visits()[0][@"url"] isEqual:URL(@"userinfo").absoluteString]);
        CHECK(![Visits()[0][@"title"] containsString:@"placeholder"]);
        CHECK([NSClassFromString(@"VeinHistory") clearHistoryWithError:NULL]);

        [view loadRequest:[NSURLRequest requestWithURL:URL(@"enter")]];
        WAIT(Visits().count == 1 && [Visits()[0][@"title"] isEqual:@"Café 1"]);
        CHECK([Visits()[0][@"url"] isEqual:URL(@"article").absoluteString]);
        [view reload];
        WAIT(Visits().count == 2 && [Visits()[1][@"title"] isEqual:@"Café 2"]);
        CHECK(![Visits()[0][@"id"] isEqual:Visits()[1][@"id"]]);

        [view loadRequest:[NSURLRequest requestWithURL:URL(@"unfinished")]];
        WAIT([view.title isEqual:@"Unfinished"]);
        CHECK(view.loading);
        [view stopLoading];
        WAIT(!view.loading);

        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        WKWebView *privateView = [browser newWebViewWithConfiguration:config];
        [privateView loadRequest:[NSURLRequest requestWithURL:URL(@"private")]];
        WAIT(!privateView.loading && [privateView.title isEqual:@"private"]);
        [browser closeWebView:privateView];

        VeinTabs *tabs = [browser featureOfClass:NSClassFromString(@"VeinTabs")];
        WKWebView *other = [tabs openRequest:[NSURLRequest requestWithURL:URL(@"background")] background:YES];
        WAIT(!other.loading && [other.title isEqual:@"background"] && Visits().count == 3);
        CHECK(browser.webView == view);
        CheckSheet(browser, NO);
    }
    WAIT(!browser.window.attachedSheet);
    VeinTestPass(browser);
}
