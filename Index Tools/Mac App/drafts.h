#import <Foundation/Foundation.h>

@interface ReviewDraftStore : NSObject
- (instancetype)initWithRoot:(NSURL *)root key:(NSString *)key;
// A successful first load atomically encrypts a validated legacy draft and its history.
// Load once before editing. A new review returns an empty dictionary.
- (NSDictionary *)loadDraft:(NSError **)error;
// Call after confirming a replacement. Preserve the previous saved draft in the
// same encrypted commit, even if the automatic checkpoint interval has not elapsed.
// A failed write keeps the request armed for retry. An unchanged save consumes it.
- (void)checkpointBeforeNextSave;
- (BOOL)saveDraft:(NSDictionary *)draft error:(NSError **)error;
- (NSArray *)history;
// Reading a version never replaces the current draft. Save explicitly to restore.
- (NSDictionary *)version:(NSString *)identifier;
@end

// Portable native backup v1: raw bytes, independent of the login keychain.
// Callers choose a strong passphrase and handle nil on any failure.
NSData *SealReviewBackup(NSData *bytes, NSString *password);
NSData *OpenReviewBackup(NSData *bytes, NSString *password);
