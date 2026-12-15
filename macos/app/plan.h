#import <Cocoa/Cocoa.h>

@interface ReviewPlan : NSObject
@property (readonly) NSString *model;
@property (readonly) NSString *accountLabel;
- (void)connect:(void (^)(NSString *error))completion;
- (void)signOut:(void (^)(NSString *error))completion;
- (void)run:(NSString *)instructions text:(NSString *)text completion:(void (^)(NSString *output, NSString *error))completion;
@end
