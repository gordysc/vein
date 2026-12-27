#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Flat, in sibling order. Each row has a unique "id", "parent" (a folder
// ID, or "" at the top level) and "title". Only pages have a "url".
// Generate new IDs with NSUUID.UUID.UUIDString. Never reuse a deleted ID.
typedef NSDictionary<NSString *, NSString *> *VeinBookmark;
enum { VeinBookmarkMaxDepth = 32 };

// Foundation + URL policy only. Does not load the destination.
NSURL *_Nullable VeinBookmarkDestination(NSString *_Nullable text);

// Main thread. A missing collection is empty. An unreadable one returns nil.
// Pass the original snapshot back unchanged to commit an edit or import.
// Success posts VeinBookmarksChanged synchronously for all windows.
NSArray<VeinBookmark> *_Nullable VeinReadBookmarks(void);
BOOL VeinWriteBookmarks(NSArray<VeinBookmark> *expected, NSArray<VeinBookmark> *replacement,
                        NSError *_Nullable *_Nullable error);

NS_ASSUME_NONNULL_END
