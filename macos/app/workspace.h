#import <Cocoa/Cocoa.h>
#import "assistant.h"

@class ReviewDraftStore;

@interface ReviewWorkspace : NSWindowController
+ (NSDictionary *)prepareDraftAtRoot:(NSURL *)root row:(NSDictionary *)row error:(NSError **)error;
- (instancetype)initWithRoot:(NSURL *)root row:(NSDictionary *)row assistant:(ReviewAssistant *)assistant
                  prepared:(NSDictionary *)prepared;
@property (copy) void (^onClose)(void);
@property (readonly) BOOL unsaved;
@property (readonly, copy) NSString *draftKey;
- (void)refreshManagedFiles;
@end
