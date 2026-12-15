#import <Foundation/Foundation.h>

@interface ReviewDraftStore : NSObject
// This initializer opens an earlier draft for reading only.
- (instancetype)initWithRoot:(NSURL *)root key:(NSString *)key;
- (instancetype)initWithRoot:(NSURL *)root key:(NSString *)key archiveKey:(NSString *)archiveKey;
- (BOOL)isCurrentRound;
// Load once before editing. A new review returns an empty dictionary.
- (NSDictionary *)loadDraft:(NSError **)error;
// A protected file loads in two steps. While locked it cannot be saved.
// The passphrase is never retained. Close the store to forget the session key.
@property (readonly) BOOL isProtected;
@property (readonly) BOOL needsUnlock;
- (NSDictionary *)unlockWithPassphrase:(NSString *)password error:(NSError **)error;
// Explicit, current-round-only changes. An empty loaded draft can be
// protected before its first edit, without ever creating a plaintext file.
- (BOOL)protectWithPassphrase:(NSString *)password error:(NSError **)error;
- (BOOL)removeProtectionWithPassphrase:(NSString *)password error:(NSError **)error;
- (void)checkpointBeforeNextSave;
- (BOOL)saveDraft:(NSDictionary *)draft error:(NSError **)error;
- (NSArray *)history;
- (NSString *)lastSavedLabel;
// Reading a version never replaces the current draft. Save explicitly to restore.
- (NSDictionary *)previewVersion:(NSString *)identifier;
- (NSDictionary *)version:(NSString *)identifier;
@end

NSString *ReviewDraftKey(NSDictionary *workflow);
// Portable native backup v1: raw bytes, independent of the login keychain.
// Callers choose a strong passphrase and handle nil on any failure.
NSData *SealReviewBackup(NSData *bytes, NSString *password);
NSData *OpenReviewBackup(NSData *bytes, NSString *password);
