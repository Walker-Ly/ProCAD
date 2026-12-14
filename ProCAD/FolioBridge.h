#import <AppKit/NSDocument.h>
#import "../ProCore/include/ProCore.h"

// NSDocumentController invokes the document initializer on its reading
// queue when a type opts into concurrent reads. Only this constructor has
// that exception to AppKit's normal UI isolation. No windows are made here.
@interface FolioDocumentBase : NSDocument
- (instancetype)init NS_SWIFT_NONISOLATED NS_DESIGNATED_INITIALIZER;
@end
