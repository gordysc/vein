#import "Browser.h"

// Implement this in the test source passed to run-app.sh. Called on the
// main thread after launch. Exit nonzero on failure.
void VeinTest(VeinBrowser *browser);
void VeinTestPass(VeinBrowser *browser);
// For tests that exercise their own exit path.
void VeinTestMarkPassed(void);
