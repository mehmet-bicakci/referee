#import "drafts.h"
#import <CommonCrypto/CommonCrypto.h>
#import <CommonCrypto/CommonKeyDerivation.h>
#import <Security/Security.h>
#import <string.h>
#import <fcntl.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <unistd.h>

static const NSUInteger historyLimit = 8;
static const NSTimeInterval checkpointInterval = 5 * 60;

static BOOL failure(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"local.peer-review.drafts" code:1
                                       userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}

// Two independent 256-bit secrets in a non-synchronizing login keychain item.
// Never create or replace a missing key while opening an encrypted document.
static NSData *draftKeys(BOOL allowCreation) {
    NSDictionary *item = @{(id)kSecClass: (id)kSecClassGenericPassword,
                           (id)kSecAttrService: @"local.peer-review-index.app.drafts",
                           (id)kSecAttrAccount: @"vault-v2",
                           (id)kSecAttrSynchronizable: @NO};
    NSMutableDictionary *query = [item mutableCopy];
    query[(id)kSecReturnData] = @YES;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound && allowCreation) {
        NSMutableData *keys = [NSMutableData dataWithLength:2*kCCKeySizeAES256];
        if (SecRandomCopyBytes(kSecRandomDefault, keys.length, keys.mutableBytes) != errSecSuccess) return nil;
        NSMutableDictionary *newItem = [item mutableCopy];
        newItem[(id)kSecValueData] = keys;
        status = SecItemAdd((__bridge CFDictionaryRef)newItem, NULL);
        if (status != errSecSuccess && status != errSecDuplicateItem) return nil;
        // Read back before trusting the new key, including concurrent creation.
        return draftKeys(NO);
    }
    id keys = CFBridgingRelease(result);
    return status == errSecSuccess && [keys isKindOfClass:NSData.class] &&
           [keys length] == 2*kCCKeySizeAES256 ? keys : nil;
}

// Format 2: encrypt-then-MAC. Authenticate the format, the fixed-width review
// key and the full IV + ciphertext before attempting CBC decryption.
static void tagFor(NSData *keys, NSString *review, const void *payload, size_t count, uint8_t *tag) {
    CCHmacContext context;
    CCHmacInit(&context, kCCHmacAlgSHA256, (const uint8_t *)keys.bytes + kCCKeySizeAES256, kCCKeySizeAES256);
    const char domain[] = "referee-drafts-v2";
    CCHmacUpdate(&context, domain, sizeof(domain));
    CCHmacUpdate(&context, review.UTF8String, [review lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
    CCHmacUpdate(&context, payload, count);
    CCHmacFinal(&context, tag);
}

static NSData *decryptDraft(NSData *keys, NSString *review, NSData *box) {
    const size_t iv = kCCBlockSizeAES128, mac = CC_SHA256_DIGEST_LENGTH;
    if (!keys || box.length < iv*2 + mac || (box.length - mac) % iv != 0) return nil;
    const uint8_t *bytes = box.bytes;
    uint8_t tag[CC_SHA256_DIGEST_LENGTH];
    tagFor(keys, review, bytes, box.length - mac, tag);
    if (timingsafe_bcmp(tag, bytes + box.length - mac, mac)) return nil;
    NSMutableData *plain = [NSMutableData dataWithLength:box.length];
    size_t written;
    if (CCCrypt(kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, keys.bytes, kCCKeySizeAES256,
                bytes, bytes + iv, box.length - iv - mac, plain.mutableBytes,
                plain.length, &written) != kCCSuccess) return nil;
    plain.length = written;
    return plain;
}

static NSData *encryptDraft(NSData *keys, NSString *review, NSData *plain) {
    if (!keys || !plain.length) return nil;
    const size_t iv = kCCBlockSizeAES128, mac = CC_SHA256_DIGEST_LENGTH;
    NSMutableData *box = [NSMutableData dataWithLength:iv + plain.length + iv + mac];
    uint8_t *bytes = box.mutableBytes;
    if (SecRandomCopyBytes(kSecRandomDefault, iv, bytes) != errSecSuccess) return nil;
    size_t written;
    if (CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, keys.bytes, kCCKeySizeAES256,
                bytes, plain.bytes, plain.length, bytes + iv, plain.length + iv, &written) != kCCSuccess) return nil;
    tagFor(keys, review, bytes, iv + written, bytes + iv + written);
    box.length = iv + written + mac;
    return box;
}

static NSData *encryptedDocument(NSData *keys, NSString *review, NSData *plain) {
    NSData *box = encryptDraft(keys, review, plain);
    if (!box) return nil;
    return [NSJSONSerialization dataWithJSONObject:@{@"format":@2, @"sealed":[box base64EncodedStringWithOptions:0]}
                                             options:0 error:nil];
}

// Backup v1: random 16-byte salt || IV || ciphertext || MAC. The salt is
// bound through key derivation. No account or review identifiers in plaintext.
static const NSUInteger saltSize = 16;
static NSString *const backupDomain = @"portable-backup-v1";

static NSData *backupKeys(NSString *password, NSData *salt) {
    NSData *utf8 = [password dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8.length || salt.length != saltSize) return nil;
    NSMutableData *keys = [NSMutableData dataWithLength:2*kCCKeySizeAES256];
    int status = CCKeyDerivationPBKDF(kCCPBKDF2, utf8.bytes, utf8.length, salt.bytes, saltSize,
                                      kCCPRFHmacAlgSHA256, 600000, keys.mutableBytes, keys.length);
    return status == kCCSuccess ? keys : nil;
}

NSData *SealReviewBackup(NSData *bytes, NSString *password) {
    NSMutableData *output = [NSMutableData dataWithLength:saltSize];
    if (SecRandomCopyBytes(kSecRandomDefault, saltSize, output.mutableBytes) != errSecSuccess) return nil;
    NSData *box = encryptDraft(backupKeys(password, output), backupDomain, bytes);
    if (!box) return nil;
    [output appendData:box];
    return output;
}

NSData *OpenReviewBackup(NSData *bytes, NSString *password) {
    if (bytes.length <= saltSize) return nil;
    NSData *salt = [bytes subdataWithRange:NSMakeRange(0, saltSize)];
    NSData *box = [bytes subdataWithRange:NSMakeRange(saltSize, bytes.length - saltSize)];
    return decryptDraft(backupKeys(password, salt), backupDomain, box);
}

static BOOL validEntry(NSDictionary *entry) {
    return [entry isKindOfClass:NSDictionary.class] &&
           [entry[@"id"] isKindOfClass:NSString.class] &&
           [entry[@"id"] length] &&
           [entry[@"label"] isKindOfClass:NSString.class] &&
           [entry[@"draft"] isKindOfClass:NSDictionary.class];
}

@implementation ReviewDraftStore {
    NSURL *_folder;
    NSString *_key;
    NSString *_filename;
    NSData *_loadedBytes;
    NSData *_keys;
    NSDictionary *_current;
    NSArray *_versions;
    NSDate *_checkpoint;
    BOOL _checkpointRequested;
}

- (instancetype)initWithRoot:(NSURL *)root key:(NSString *)key {
    self = [super init];
    if (self && root.isFileURL && key.length == 27 &&
        [key rangeOfString:@"^pr-[a-f0-9]{24}$" options:NSRegularExpressionSearch].location == 0) {
        _folder = [root URLByAppendingPathComponent:@"Index Tools/native drafts" isDirectory:YES];
        _key = [key copy];
        _filename = [_key stringByAppendingPathExtension:@"json"];
    }
    return self;
}

// Keep the lock on a separate inode because each commit replaces the json file.
- (BOOL)withLockedFile:(BOOL (^)(int directory, NSData *bytes, NSError **error))operation error:(NSError **)error {
    if (!_key) return failure(error, @"invalid review key or archive location.");
    NSFileManager *manager = NSFileManager.defaultManager;
    if ([manager destinationOfSymbolicLinkAtPath:_folder.URLByDeletingLastPathComponent.path error:nil])
        return failure(error, @"the archive tools folder must be a local directory.");
    if (![manager createDirectoryAtURL:_folder withIntermediateDirectories:YES
                            attributes:@{NSFilePosixPermissions:@0700} error:error]) return NO;
    int directory = open(_folder.fileSystemRepresentation, O_DIRECTORY | O_RDONLY | O_NOFOLLOW);
    if (directory < 0) return failure(error, @"could not access the local draft folder.");
    int lock = openat(directory, ".draft.lock", O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
    @try {
        if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB) < 0)
            return failure(error, @"draft storage is busy or unavailable. try saving again.");
        int file = openat(directory, _filename.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
        if (file < 0) {
            if (errno == ENOENT) return operation(directory, nil, error);
            return failure(error, @"could not read the saved draft. check local file access.");
        }
        struct stat info;
        if (fstat(file, &info) < 0 || !S_ISREG(info.st_mode)) {
            close(file);
            return failure(error, @"the draft must be a regular file.");
        }
        NSFileHandle *handle = [[NSFileHandle alloc] initWithFileDescriptor:file closeOnDealloc:YES];
        NSData *bytes = [handle readDataToEndOfFileAndReturnError:error];
        [handle closeFile];
        if (!bytes.length || bytes.length != (NSUInteger)info.st_size)
            return failure(error, @"the existing draft is empty or incomplete. saving is blocked.");
        return operation(directory, bytes, error);
    } @finally {
        if (lock >= 0) close(lock);
        close(directory);
    }
}

- (NSDictionary *)loadDraft:(NSError **)error {
    @synchronized (self) {
        _versions = nil;
        _keys = nil;
        _checkpoint = nil;
        _checkpointRequested = NO;
        BOOL loaded = [self withLockedFile:^BOOL(int directory, NSData *bytes, NSError **error) {
            NSDictionary *document = bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
            BOOL sealed = [document isKindOfClass:NSDictionary.class] && [@2 isEqual:document[@"format"]];
            if (sealed) {
                self->_keys = draftKeys(NO);
                if (!self->_keys) return failure(error, @"the draft key is unavailable. check your login keychain or restore it from backup. saving is blocked.");
                NSString *encoded = document[@"sealed"];
                NSData *box = [encoded isKindOfClass:NSString.class] ?
                    [[NSData alloc] initWithBase64EncodedString:encoded options:0] : nil;
                NSData *plain = decryptDraft(self->_keys, self->_key, box);
                if (!plain) return failure(error, @"could not authenticate this draft. check the keychain, review and backup. saving is blocked.");
                document = [NSJSONSerialization JSONObjectWithData:plain options:0 error:nil];
            }
            if (bytes && (![document isKindOfClass:NSDictionary.class] ||
                          ![document[@"format"] isEqual:@1] ||
                          ![document[@"key"] isEqual:self->_key] ||
                          !validEntry(document[@"current"]) ||
                          ![document[@"history"] isKindOfClass:NSArray.class] ||
                          [document[@"history"] count] > historyLimit))
                return failure(error, @"the draft is damaged or belongs to another review. saving is blocked.");
            for (NSDictionary *entry in document[@"history"]) {
                if (!validEntry(entry)) return failure(error, @"draft history is damaged. saving is blocked.");
            }
            if (bytes && !sealed) {
                // Preserve the original bytes and all checkpoints in the encrypted file.
                self->_keys = draftKeys(YES);
                NSData *replacement = encryptedDocument(self->_keys, self->_key, bytes);
                if (!replacement) return failure(error, @"could not encrypt the legacy draft. check keychain access. original unchanged.");
                if (!commit(directory, self->_filename, replacement, error)) return NO;
                bytes = replacement;
            }
            self->_loadedBytes = bytes;
            self->_current = document[@"current"];
            self->_versions = document[@"history"] ?: @[];
            return YES;
        } error:error];
        if (!loaded) return nil;
        return _current[@"draft"] ?: @{};
    }
}

static BOOL commit(int directory, NSString *filename, NSData *data, NSError **error) {
    NSString *temporary = [@"." stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];
    int file = openat(directory, temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (file < 0) return failure(error, @"could not create a private draft file.");
    NSFileHandle *handle = [[NSFileHandle alloc] initWithFileDescriptor:file closeOnDealloc:YES];
    BOOL written = [handle writeData:data error:error] && [handle synchronizeAndReturnError:error];
    BOOL closed = [handle closeAndReturnError:error];
    if (written && closed && renameat(directory, temporary.fileSystemRepresentation,
                                      directory, filename.fileSystemRepresentation) == 0) return YES;
    unlinkat(directory, temporary.fileSystemRepresentation, 0);
    return failure(error, @"could not save the draft. check available space and file access.");
}

- (void)checkpointBeforeNextSave {
    @synchronized (self) {
        _checkpointRequested = YES;
    }
}

- (BOOL)saveDraft:(NSDictionary *)draft error:(NSError **)error {
    @synchronized (self) {
        if (!_versions) return failure(error, @"load the review before saving.");
        if (![draft isKindOfClass:NSDictionary.class] || ![NSJSONSerialization isValidJSONObject:draft])
            return failure(error, @"invalid review draft.");
        return [self withLockedFile:^BOOL(int directory, NSData *bytes, NSError **error) {
            if (bytes != self->_loadedBytes && ![bytes isEqualToData:self->_loadedBytes])
                return failure(error, @"another window changed this draft. keep your edits and reopen before saving.");
            if ([draft isEqual:self->_current[@"draft"]]) {
                self->_checkpointRequested = NO;
                return YES;
            }
            NSDate *now = NSDate.date;
            NSMutableArray *versions = [self->_versions mutableCopy];
            BOOL checkpoint = self->_current && (self->_checkpointRequested || !self->_checkpoint ||
                [now timeIntervalSinceDate:self->_checkpoint] >= checkpointInterval);
            if (checkpoint) {
                [versions insertObject:self->_current atIndex:0];
                if (versions.count > historyLimit) [versions removeLastObject];
            }
            NSString *label = [NSDateFormatter localizedStringFromDate:now dateStyle:NSDateFormatterMediumStyle
                                                              timeStyle:NSDateFormatterMediumStyle];
            NSDictionary *entry = @{@"id":NSUUID.UUID.UUIDString.lowercaseString, @"label":label, @"draft":draft};
            NSDictionary *document = @{@"format":@1, @"key":self->_key, @"current":entry, @"history":versions};
            NSData *encoded = [NSJSONSerialization dataWithJSONObject:document
                                    options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:error];
            if (!encoded) return NO;
            NSData *keys = draftKeys(self->_loadedBytes == nil);
            if (!keys || (self->_keys && ![self->_keys isEqualToData:keys]))
                return failure(error, @"draft key unavailable or changed. check the login keychain. edits were not saved.");
            NSData *sealed = encryptedDocument(keys, self->_key, encoded);
            if (!sealed) return failure(error, @"could not encrypt the draft. edits were not saved.");
            if (!commit(directory, self->_filename, sealed, error)) return NO;
            self->_keys = keys;
            self->_loadedBytes = sealed;
            self->_current = [NSJSONSerialization JSONObjectWithData:encoded options:0 error:nil][@"current"];
            self->_versions = versions;
            if (checkpoint) self->_checkpoint = now;
            self->_checkpointRequested = NO;
            return YES;
        } error:error];
    }
}

- (NSArray *)history {
    @synchronized (self) {
        NSMutableArray *items = [NSMutableArray array];
        for (NSDictionary *entry in _versions) [items addObject:@{@"id":entry[@"id"], @"label":entry[@"label"]}];
        return items;
    }
}

- (NSDictionary *)version:(NSString *)identifier {
    @synchronized (self) {
        for (NSDictionary *entry in _versions) {
            if ([entry[@"id"] isEqual:identifier]) return entry[@"draft"];
        }
        return nil;
    }
}
@end
