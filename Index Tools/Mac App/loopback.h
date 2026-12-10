#import <Foundation/Foundation.h>

// Keep the listener for the duration of one authorization attempt. Start and
// cancel on the main thread. Cancellation discards the pending completion.
@interface ReviewLoopback : NSObject
- (NSString *)startWithState:(NSString *)state
                 completion:(void (^)(NSString *code, NSString *clientID, NSString *error))completion;
- (void)cancel;
@end
