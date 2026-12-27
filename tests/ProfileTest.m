#import "TestApp.h"
#import "Profile.h"
#import <sys/stat.h>

#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "Profile assertion %d\n", __LINE__); exit(1); } } while (0)

static void waitForPage(WKWebView *view, NSURL *url, NSString *title, dispatch_block_t done) {
    if (!view.loading && [url isEqual:view.URL] && view.title.length) {
        CHECK([view.title isEqual:title]);
        done();
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50000000), dispatch_get_main_queue(), ^{
        waitForPage(view, url, title, done);
    });
}

static void visit(WKWebView *view, NSString *host, NSString *path, NSString *title, dispatch_block_t done) {
    NSString *port = NSProcessInfo.processInfo.environment[@"PROFILE_PORT"];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://%@:%@/%@", host, port, path]];
    [view loadRequest:[NSURLRequest requestWithURL:url]];
    waitForPage(view, url, title, done);
}

static void finish(VeinBrowser *browser) {
    fprintf(stderr, "Profile step closing\n");
    if (getenv("PROFILE_QUIT")) {
        VeinTestMarkPassed();
        [NSTimer scheduledTimerWithTimeInterval:0 repeats:NO block:^(NSTimer *timer) {
            [NSApp terminate:nil];
        }];
    } else VeinTestPass(browser);
}

void VeinTest(VeinBrowser *browser) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fprintf(stderr, "Profile step startup\n"); });
    NSString *phase = NSProcessInfo.processInfo.environment[@"PROFILE_PHASE"];
    WKWebView *view = browser.webView;
    WKWebsiteDataStore *store = view.configuration.websiteDataStore;
    // Let the initial file navigation commit before starting a loopback load.
    BOOL unavailable = [phase isEqual:@"unavailable"];
    if (unavailable ? !browser.window.attachedSheet : (view.loading || !view.title.length)) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50000000), dispatch_get_main_queue(), ^{
            VeinTest(browser);
        });
        return;
    }
    Class profile = NSClassFromString(@"VeinProfile");
    CHECK([profile shutdownGrace] == 0);
    fprintf(stderr, "Profile step records\n");
    NSError *error;
    NSString *key = @"test.preference";
    NSString *value = @"profile-sentinel";
    id saved = [profile objectForKey:key error:&error];
    if (unavailable) {
        CHECK(!store.persistent && !saved && error);
        CHECK(![profile setObject:value forKey:key error:&error] && error);
        [browser.window endSheet:browser.window.attachedSheet];
        finish(browser);
        return;
    }
    CHECK(store.persistent && store.identifier && !error);
    NSString *site = @"127.0.0.1";
    if ([phase isEqual:@"signin"]) {
        CHECK(!saved);
        CHECK([profile setObject:value forKey:key error:&error]);
        CHECK([profile setObject:@[@{@"name": value}] forKey:@"test.records" error:&error]);
        // Fail the atomic replacement while leaving the original readable.
        NSString *home = NSProcessInfo.processInfo.environment[@"VEIN_TEST_HOME"];
        NSString *directory = [home stringByAppendingPathComponent:@"Library/Application Support/Vein"];
        // Remove the mirror first so its cleanup cannot fail before the write.
        NSString *recovery = [directory stringByAppendingPathComponent:@"recovery.plist"];
        CHECK([NSFileManager.defaultManager removeItemAtPath:recovery error:&error]);
        CHECK(chmod(directory.fileSystemRepresentation, 0500) == 0);
        BOOL wrote = [profile setObject:@"replacement" forKey:key error:&error];
        CHECK(chmod(directory.fileSystemRepresentation, 0700) == 0);
        CHECK(!wrote && error && ![error.description containsString:home]);
        CHECK([[profile objectForKey:key error:&error] isEqual:value] && !error);
        CHECK([profile setObject:value forKey:key error:&error]);
        fprintf(stderr, "Profile step first\n");
        visit(view, site, @"signin", @"guest-saved", ^{
            // A new normal tab must see both the cookie and local storage.
            fprintf(stderr, "Profile step second\n");
            WKWebView *other = [browser newWebView];
            CHECK([other.configuration.websiteDataStore.identifier isEqual:store.identifier]);
            [browser showWebView:other];
            visit(other, site, @"state", @"member-saved", ^{
                [browser showWebView:view];
                [browser closeWebView:other];
                finish(browser);
            });
        });
        return;
    }
    id records = [profile objectForKey:@"test.records" error:&error];
    if ([phase isEqual:@"empty"]) {
        CHECK(!saved && !records && !error);
        fprintf(stderr, "Profile step session\n");
        visit(view, site, @"state", @"guest-empty", ^{
            [view evaluateJavaScript:@"localStorage.getItem('other')" completionHandler:^(id value, NSError *failure) {
                CHECK(!failure);
                if (getenv("PROFILE_KEEP")) CHECK([value isEqual:@"keep"]);
                else CHECK([value isEqual:NSNull.null]);
                finish(browser);
            }];
        });
        return;
    }

    CHECK([saved isEqual:value] && [records isEqual:@[@{@"name": value}]] && !error);
    CHECK([profile setObject:nil forKey:key error:&error]);
    CHECK([profile setObject:nil forKey:@"test.records" error:&error]);
    fprintf(stderr, "Profile step unrelated\n");
    visit(view, @"localhost", @"state", @"guest-empty", ^{
        fprintf(stderr, "Profile step session\n");
        visit(view, site, @"state", @"member-saved", ^{
            if ([phase isEqual:@"clear"]) {
                fprintf(stderr, "Profile step clearing\n");
                [store removeDataOfTypes:WKWebsiteDataStore.allWebsiteDataTypes
                          modifiedSince:NSDate.distantPast completionHandler:^{ finish(browser); }];
            } else {
                CHECK([phase isEqual:@"signout"]);
                CHECK([profile shutdownGrace] > 0);
                fprintf(stderr, "Profile step logout\n");
                visit(view, site, @"signout", @"member-empty", ^{
                    visit(view, site, @"state", @"guest-empty", ^{ finish(browser); });
                });
            }
        });
    });
}
