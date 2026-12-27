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
    [menu update];
    CHECK(item.enabled && [item.keyEquivalent isEqual:@"y"]);
    CHECK([NSApp sendAction:item.action to:item.target from:item]);
    [menu update];
    CHECK(!item.enabled && !browser.window.attachedSheet.preventsApplicationTerminationWhenModal);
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
    NSDate *latestTime = Visits().lastObject[@"time"];
    NSString *expectedDate = [NSDateFormatter localizedStringFromDate:latestTime
                                                            dateStyle:NSDateFormatterMediumStyle
                                                            timeStyle:NSDateFormatterMediumStyle];
    CHECK([[table.dataSource tableView:table objectValueForTableColumn:table.tableColumns[2] row:0]
        isEqual:expectedDate]);
    [NSNotificationCenter.defaultCenter postNotificationName:NSSystemTimeZoneDidChangeNotification object:nil];
    CHECK([[table.dataSource tableView:table objectValueForTableColumn:table.tableColumns[2] row:0]
        isEqual:expectedDate]);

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
        CHECK(!table.tableColumns[0].editable && table.clickedRow == -1);
        CHECK([NSApp sendAction:table.doubleAction to:table.target from:table]);
        CHECK(browser.window.attachedSheet);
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

static NSArray<NSString *> *MatchedTitles(NSString *query, NSUInteger limit) {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    [VeinHistory enumerateMatchesForQuery:query usingBlock:^BOOL(NSString *title, NSURL *url) {
        [titles addObject:title];
        return !limit || titles.count < limit;
    }];
    return titles;
}

static void CheckRetentionAndTitles(WKWebView *view) {
    // Seed >1,000 valid visits interspersed with invalid/malformed entries (and a tail invalid row)
    // while snapshot is still unloaded so ReadVisits() exercises reverse-pruned cold load.
    NSMutableArray *seed = [NSMutableArray array];
    NSString *oversized = [URL(@"big#").absoluteString stringByPaddingToLength:16500 withString:@"x" startingAtIndex:0];
    for (int i = 0; i < 1150; i++) {
        if (i % 50 == 10) [seed addObject:@"not-a-dictionary"];
        if (i % 50 == 20) [seed addObject:@{@"id": @"cred", @"time": NSDate.date, @"title": @"Éclair bad",
                                            @"url": @"http://user:pass@127.0.0.1/cred"}];
        if (i % 50 == 30) [seed addObject:@{@"id": @"file", @"time": NSDate.date, @"title": @"Éclair file",
                                            @"url": @"file:///etc/hosts"}];
        if (i % 50 == 40) [seed addObject:@{@"id": @"big", @"time": NSDate.date, @"title": @"Éclair big",
                                            @"url": oversized}];
        NSString *title = i == 1149 ? @"Éclair news" : [NSString stringWithFormat:@"Éclair %d", i];
        [seed addObject:@{@"id": @(i).stringValue, @"time": NSDate.date, @"title": title,
                          @"url": URL(@"old").absoluteString}];
    }
    [seed addObject:@{@"invalid": @"row"}];
    CHECK([NSClassFromString(@"VeinProfile") setObject:seed forKey:@"history.visits" error:NULL]);

    // Verify reverse-pruned cold load, limit truncation, diacritics, boundary check, and locale invalidation.
    NSArray<NSString *> *top5 = MatchedTitles(@"eclair", 5);
    NSArray<NSString *> *expectedTop5 = @[@"Éclair news", @"Éclair 1148", @"Éclair 1147", @"Éclair 1146", @"Éclair 1145"];
    CHECK([top5 isEqual:expectedTop5]);
    NSArray<NSString *> *allEclair = MatchedTitles(@"ECLAIR", 0);
    CHECK(allEclair.count == 1000 && [allEclair.firstObject isEqual:@"Éclair news"] &&
          [allEclair.lastObject isEqual:@"Éclair 150"]);
    CHECK(!MatchedTitles(@"eclair 149", 0).count);
    CHECK(MatchedTitles(@"eclair 150", 0).count == 1);
    CHECK(!MatchedTitles(@"shttp", 0).count);
    [NSNotificationCenter.defaultCenter postNotificationName:NSCurrentLocaleDidChangeNotification object:nil];
    CHECK(MatchedTitles(@"eclair news", 0).count == 1);

    [view loadRequest:[NSURLRequest requestWithURL:URL(@"long-title")]];
    WAIT(!view.loading && [Visits().lastObject[@"title"] hasPrefix:@"zz"]);
    CHECK([Visits().lastObject[@"title"] length] == 511);
    CHECK(Visits().count == 1000 && [Visits().firstObject[@"id"] isEqual:@"151"]);
    // Verify search index invalidated after append + prune mutation.
    CHECK(!MatchedTitles(@"eclair 150", 0).count);
    CHECK(MatchedTitles(@"zzzzz", 0).count == 1);
    Class history = NSClassFromString(@"VeinHistory");
    CHECK([history clearHistoryWithError:NULL]);
    CHECK(!MatchedTitles(@"zzzzz", 0).count);

    [view loadRequest:[NSURLRequest requestWithURL:URL(@"untitled")]];
    WAIT(!view.loading && Visits().count == 1);
    [view evaluateJavaScript:@"history.pushState({}, '', '/route2'); document.title = 'Route two'"
           completionHandler:nil];
    WAIT([view.title isEqual:@"Route two"]);
    CHECK([Visits().firstObject[@"title"] isEqual:URL(@"untitled").absoluteString]);

    [view evaluateJavaScript:@"document.querySelector('a').click()" completionHandler:nil];
    WAIT(!view.loading && Visits().count == 2 && [view.URL isEqual:URL(@"link")]);
    [view loadRequest:[NSURLRequest requestWithURL:URL(@"link")]];
    WAIT(!view.loading && Visits().count == 3);
    CHECK([Visits()[1][@"url"] isEqual:Visits()[2][@"url"]]);
    [view goBack];
    WAIT(!view.loading && Visits().count == 4);
    CHECK([history clearHistoryWithError:NULL]);
}

static void CheckReplacements(WKWebView *view) {
    Class history = NSClassFromString(@"VeinHistory");
    [view loadRequest:[NSURLRequest requestWithURL:URL(@"reading")]];
    WAIT(!view.loading && Visits().count == 1);
    // A later replacement (such as a session timeout) is a distinct visit.
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.2]];
    [view evaluateJavaScript:@"location.replace('/login')" completionHandler:nil];
    WAIT(!view.loading && [view.title isEqual:@"login"]);
    CHECK(Visits().count == 2 && [Visits().firstObject[@"url"] isEqual:URL(@"reading").absoluteString]);
    CHECK([history clearHistoryWithError:NULL]);

    [view loadRequest:[NSURLRequest requestWithURL:URL(@"rewrite")]];
    WAIT(!view.loading && [view.URL isEqual:URL(@"clean")] && [view.title isEqual:@"Clean title"]);
    CHECK([Visits().lastObject[@"title"] isEqual:@"Clean title"]);
    CHECK([history clearHistoryWithError:NULL]);

    NSString *longPath = [@"large#" stringByPaddingToLength:17000 withString:@"x" startingAtIndex:0];
    [view loadRequest:[NSURLRequest requestWithURL:URL(longPath)]];
    WAIT(!view.loading && [view.title isEqual:@"large"]);
    CHECK(!Visits().count);
}

static void CheckLateTitleAfterDeletion(VeinBrowser *browser) {
    WKWebView *view = browser.webView;
    [view loadRequest:[NSURLRequest requestWithURL:URL(@"untitled")]];
    WAIT(!view.loading && Visits().count == 1);
    [[browser featureOfClass:NSClassFromString(@"VeinHistory")] showHistory:nil];
    NSView *content = browser.window.attachedSheet.contentView;
    NSTableView *table = Find(content, NSTableView.class, nil);
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    Click(content, @"Delete Visit");
    [view evaluateJavaScript:@"document.title = 'Late title'" completionHandler:nil];
    WAIT([view.title isEqual:@"Late title"]);
    CHECK(!Visits().count && !table.numberOfRows);
    Click(content, @"Done");
    WAIT(!browser.window.attachedSheet);
}

static void CheckClearDuringLoad(VeinBrowser *browser) {
    WKWebView *view = browser.webView;
    WKWebView *other = [browser newWebView];
    [view loadRequest:[NSURLRequest requestWithURL:URL(@"committed")]];
    [other loadRequest:[NSURLRequest requestWithURL:URL(@"provisional")]];
    NSString *home = NSProcessInfo.processInfo.environment[@"VEIN_TEST_HOME"];
    WAIT([NSFileManager.defaultManager fileExistsAtPath:[home stringByAppendingPathComponent:@"provisional"]]);
    WAIT([view.title isEqual:@"Committed"] && view.loading && other.loading);
    CHECK([NSClassFromString(@"VeinHistory") clearHistoryWithError:NULL]);
    [view evaluateJavaScript:@"fetch('/release'); void 0" completionHandler:nil];
    WAIT(!view.loading && !other.loading && [other.title isEqual:@"Released"]);
    CHECK(!Visits().count);
    [browser closeWebView:other];
}

static void CheckLeavePrompt(VeinBrowser *browser) {
    WKWebView *view = browser.webView;
    NSWindow *window = browser.window;
    [view loadRequest:[NSURLRequest requestWithURL:URL(@"edit")]];
    [window makeFirstResponder:view];
    WAIT(!view.loading && Visits().count == 4 && [view.title isEqual:@"Editing"]);
    [window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
        characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7]];
    WAIT(Find(window.attachedSheet.contentView, NSButton.class, @"Leave"));
    Click(window.attachedSheet.contentView, @"Cancel");
    WAIT(!window.attachedSheet && !view.loading);

    // Menu and sheet actions need not send mouse or key events to the
    // browser window. Each explicit Open should still be able to ask again.
    NSMenu *menu = [NSApp.mainMenu itemWithTitle:@"History"].submenu;
    for (NSString *choice in @[@"Cancel", @"Leave"]) {
        [menu update];
        [menu performActionForItemAtIndex:[menu indexOfItemWithTitle:@"Show All History"]];
        NSView *content = window.attachedSheet.contentView;
        Search(Find(content, NSSearchField.class, nil), @"/background");
        NSTableView *table = Find(content, NSTableView.class, nil);
        CHECK(table.numberOfRows == 1);
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        Click(content, @"Open");
        WAIT(Find(window.attachedSheet.contentView, NSButton.class, @"Leave"));
        Click(window.attachedSheet.contentView, choice);
        WAIT(!window.attachedSheet);
        if ([choice isEqual:@"Cancel"]) {
            [view evaluateJavaScript:@"document.title = document.querySelector('input').value" completionHandler:nil];
            WAIT(!view.loading && [view.title isEqual:@"x"]);
            CHECK(Visits().count == 4);
        }
    }
    WAIT(!view.loading && Visits().count == 5 && [view.URL isEqual:URL(@"background")]);
}

void VeinTest(VeinBrowser *browser) {
    WKWebView *view = browser.webView;
    WAIT(!view.loading && [browser isStartPage:view.URL]);
    if ([NSProcessInfo.processInfo.environment[@"HISTORY_PHASE"] isEqual:@"restart"]) {
        [browser focusAddress];
        CheckSheet(browser, YES);
        WAIT(!view.loading && Visits().count == 3 && [Visits().lastObject[@"title"] isEqual:@"Café 3"]);
        CHECK([view.URL isEqual:URL(@"article")]);
        WAIT(!browser.addressField.currentEditor && [browser.addressField.stringValue isEqual:view.URL.absoluteString]);
        CheckLeavePrompt(browser);

        Class history = NSClassFromString(@"VeinHistory");
        [[browser featureOfClass:history] showHistory:nil];
        NSView *content = browser.window.attachedSheet.contentView;
        NSTableView *table = Find(content, NSTableView.class, nil);
        CHECK(table.numberOfRows == 5);
        CHECK([history clearHistoryWithError:NULL]);
        CHECK(table.numberOfRows == 0 && !Visits());
        CHECK([NSClassFromString(@"VeinProfile") objectForKey:@"bookmarks.items.v1" error:NULL]);
        Click(content, @"Done");
    } else {
        CHECK(!Visits().count);
        NSMenu *menu = [NSApp.mainMenu itemWithTitle:@"History"].submenu;
        NSMenuItem *item = [menu itemWithTitle:@"Show All History"];
        [browser.window miniaturize:nil];
        WAIT(browser.window.miniaturized);
        [menu update];
        CHECK(item && !item.enabled);
        [NSApp sendAction:item.action to:item.target from:item];
        CHECK(!browser.window.attachedSheet);
        [browser.window deminiaturize:nil];
        WAIT(!browser.window.miniaturized);
        CheckRetentionAndTitles(view);
        CheckReplacements(view);
        CheckLateTitleAfterDeletion(browser);
        CheckClearDuringLoad(browser);
        NSURLComponents *components = [NSURLComponents componentsWithURL:URL(@"userinfo") resolvingAgainstBaseURL:NO];
        components.user = @"placeholder";
        [view loadRequest:[NSURLRequest requestWithURL:components.URL]];
        WAIT(!view.loading && Visits().count == 1);
        CHECK([Visits()[0][@"url"] isEqual:URL(@"userinfo").absoluteString]);
        CHECK(![Visits()[0][@"title"] containsString:@"placeholder"]);
        CHECK([NSClassFromString(@"VeinHistory") clearHistoryWithError:NULL]);

        [view loadRequest:[NSURLRequest requestWithURL:URL(@"enter")]];
        WAIT(!view.loading && [view.title isEqual:@"Café 1"]);
        CHECK(Visits().count == 1 && [Visits()[0][@"title"] isEqual:@"Café 1"]);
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
