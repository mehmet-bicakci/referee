#import <Cocoa/Cocoa.h>

@interface ReviewAssistant : NSObject
- (void)connect:(NSString *)action window:(NSWindow *)window completion:(void (^)(NSString *message))completion;
- (NSString *)providerLabel;
- (void)request:(NSDictionary *)request window:(NSWindow *)window
     completion:(void (^)(NSString *output, NSString *error))completion;
@end
