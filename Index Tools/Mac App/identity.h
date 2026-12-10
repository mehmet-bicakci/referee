#import <Foundation/Foundation.h>

// Completion always runs on the main queue. A nil nonce is reserved for refresh.
// The caller compares the subject to the selected account and checks granted scopes.
void VerifyChatGPTIdentity(NSString *jwt, NSString *clientID, NSString *nonce,
                           void (^completion)(NSString *subject, NSString *error));
