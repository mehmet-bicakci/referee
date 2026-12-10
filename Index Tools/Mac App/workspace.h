#import <Cocoa/Cocoa.h>
#import "assistant.h"

@interface ReviewWorkspace : NSWindowController
- (instancetype)initWithRoot:(NSURL *)root row:(NSDictionary *)row assistant:(ReviewAssistant *)assistant;
@property (copy) void (^onClose)(void);
@property (readonly) BOOL unsaved;
@end
