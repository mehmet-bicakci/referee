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
static const NSUInteger saltSize = 16;
static const NSUInteger plainLimit = 64000000;
// Allow for base64 expansion, salt, IV, authentication tag and JSON framing.
static const NSUInteger fileLimit = 86000000;
static NSMutableData *backupKeys(NSString *password, NSData *salt);
static NSData *decryptDraft(NSData *keys, NSString *review, NSData *box);
static NSData *encryptDraft(NSData *keys, NSString *review, NSData *plain);

static BOOL failure(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"local.peer-review.drafts" code:1
                                       userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}

// Opening a Desktop folder for a directory descriptor can block in the native GUI even
// when individual files in the folder are available. Hold the same lock files as before,
// open only named regular files, and verify that the containing directory did not change.
static BOOL folderIdentity(NSURL *url, struct stat *info) {
    NSString *path=url.path.stringByStandardizingPath;
    return path.length && lstat(path.fileSystemRepresentation, info)==0 && S_ISDIR(info->st_mode);
}
static BOOL folderUnchanged(NSURL *url,const struct stat *prior) {
    struct stat recent;
    return folderIdentity(url,&recent) && recent.st_dev==prior->st_dev && recent.st_ino==prior->st_ino;
}
static BOOL sameRegularFile(NSURL *url,int fd) {
    struct stat opened,named;
    return fd>=0 && fstat(fd,&opened)==0 && S_ISREG(opened.st_mode) &&
        lstat(url.fileSystemRepresentation,&named)==0 && S_ISREG(named.st_mode) &&
        opened.st_dev==named.st_dev && opened.st_ino==named.st_ino;
}
static int openStorageFile(NSURL *url,int flags) {
    return open(url.fileSystemRepresentation,flags|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC,0600);
}
// Use the system file-handle read path for an existing lock, including any
// access the owner approved in the Open panel. Confirm the named regular inode
// before and after the open; never read through a final symlink.
static NSFileHandle *readExistingLock(NSURL *url){
    struct stat expected;
    if(lstat(url.fileSystemRepresentation,&expected)<0 || !S_ISREG(expected.st_mode))return nil;
    NSFileHandle *handle=[NSFileHandle fileHandleForReadingFromURL:url error:nil];
    if(handle && !sameRegularFile(url,handle.fileDescriptor)){[handle closeFile];return nil;}
    return handle;
}

static BOOL validEntry(NSDictionary *entry) {
    return [entry isKindOfClass:NSDictionary.class] &&
           [entry[@"id"] isKindOfClass:NSString.class] &&
           [entry[@"id"] length] &&
           [entry[@"label"] isKindOfClass:NSString.class] &&
           [entry[@"draft"] isKindOfClass:NSDictionary.class];
}

static NSDictionary *validDocument(id document, NSString *key) {
    if (![document isKindOfClass:NSDictionary.class] || ![document[@"format"] isEqual:@1] ||
        ![document[@"key"] isEqual:key] || !validEntry(document[@"current"]) ||
        ![document[@"history"] isKindOfClass:NSArray.class] || [document[@"history"] count] > historyLimit) return nil;
    for (id entry in document[@"history"]) if (!validEntry(entry)) return nil;
    return document;
}

static NSDictionary *parseDocument(NSData *bytes, NSString *key) {
    if (!bytes.length || bytes.length > plainLimit) return nil;
    return validDocument([NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil],key);
}

// Format 3 wraps the whole format-1 document, including all checkpoints.
// The salt selects the keys. The MAC binds the version and the exact review
// and round, separately from portable backups, which have a different domain.
static NSString *draftDomain(NSString *key) {
    return [@"local-draft-v3|" stringByAppendingString:key];
}

static NSData *decodeField(id value) {
    return [value isKindOfClass:NSString.class] ?
        [[NSData alloc] initWithBase64EncodedString:value options:0] : nil;
}

static NSData *openProtectedBytes(NSData *bytes, NSData *keys, NSString *key, NSData *salt) {
    id wrapper = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
    if (![wrapper isKindOfClass:NSDictionary.class] || [wrapper count]!=3 ||
        ![wrapper[@"format"] isEqual:@3] || ![decodeField(wrapper[@"salt"]) isEqualToData:salt]) return nil;
    return decryptDraft(keys,draftDomain(key),decodeField(wrapper[@"sealed"]));
}

static NSData *protectedBytes(NSData *plain, NSData *keys, NSString *key, NSData *salt) {
    if (!keys || salt.length != saltSize || !plain.length || plain.length>plainLimit) return nil;
    NSData *box = encryptDraft(keys,draftDomain(key),plain);
    if (!box) return nil;
    NSDictionary *wrapper = @{@"format":@3, @"salt":[salt base64EncodedStringWithOptions:0],
                              @"sealed":[box base64EncodedStringWithOptions:0]};
    return [NSJSONSerialization dataWithJSONObject:wrapper options:NSJSONWritingWithoutEscapingSlashes error:nil];
}

NSString *ReviewDraftKey(NSDictionary *workflow) {
    id key = workflow[@"review_key"];
    if (![key isKindOfClass:NSString.class] || [key length] != 27 ||
        [key rangeOfString:@"^pr-[a-f0-9]{24}$" options:NSRegularExpressionSearch].location != 0) return nil;
    id rounds = workflow[@"native_rounds"];
    if (rounds && ![rounds isKindOfClass:NSArray.class]) return nil;
    if (![rounds count]) return key;
    NSMutableSet *ids = [NSMutableSet set];
    for (id round in rounds) {
        id identifier = [round isKindOfClass:NSDictionary.class] ? round[@"id"] : nil;
        if (![identifier isKindOfClass:NSString.class] || [identifier length] != 24 ||
            [identifier rangeOfString:@"^[a-f0-9]{24}$" options:NSRegularExpressionSearch].location != 0 ||
            [ids containsObject:identifier] || ![round[@"opened_at"] isKindOfClass:NSString.class]) return nil;
        [ids addObject:identifier];
    }
    return [NSString stringWithFormat:@"%@-r-%@", key, [[rounds lastObject] objectForKey:@"id"]];
}

@implementation ReviewDraftStore {
    NSURL *_folder;
    NSURL *_tools;
    NSString *_archiveKey;
    NSString *_key;
    NSString *_filename;
    NSData *_loadedBytes;
    NSData *_salt;
    NSMutableData *_keys;
    NSDictionary *_current;
    NSArray *_versions;
    NSDate *_checkpoint;
    BOOL _restoring;
}

- (void)dealloc {
    [_keys resetBytesInRange:NSMakeRange(0,_keys.length)];
}

- (BOOL)isProtected {
    @synchronized (self) { return _salt != nil; }
}

- (BOOL)needsUnlock {
    @synchronized (self) { return _salt && !_keys; }
}

- (void)checkpointBeforeNextSave {
    @synchronized (self) { _restoring = YES; }
}

- (instancetype)initWithRoot:(NSURL *)root key:(NSString *)key {
    self = [super init];
    if (self && root.isFileURL && (key.length == 27 || key.length == 54) &&
        [key rangeOfString:@"^pr-[a-f0-9]{24}(-r-[a-f0-9]{24})?$" options:NSRegularExpressionSearch].location == 0) {
        _tools = [root URLByAppendingPathComponent:@"index tools" isDirectory:YES];
        _folder = [root URLByAppendingPathComponent:@"index tools/native drafts" isDirectory:YES];
        _key = [key copy];
        _filename = [_key stringByAppendingPathExtension:@"json"];
    }
    return self;
}

- (instancetype)initWithRoot:(NSURL *)root key:(NSString *)key archiveKey:(NSString *)archiveKey {
    self = [self initWithRoot:root key:key];
    if (self && _key && archiveKey.length) _archiveKey = [archiveKey copy];
    return self;
}

// The same lock gates workflow transitions. A stale window cannot save into an earlier round.
- (BOOL)withCurrentRound:(BOOL (^)(NSError **))operation error:(NSError **)error {
    if (!_archiveKey) return failure(error, @"earlier rounds are read-only.");
    struct stat toolsInfo;
    if(!folderIdentity(_tools,&toolsInfo))return failure(error,@"could not verify the current review folder.");
    NSURL *lockURL=[_tools URLByAppendingPathComponent:@".index.lock" isDirectory:NO];
    NSURL *workflowURL=[_tools URLByAppendingPathComponent:@"review workflow.json" isDirectory:NO];
    // The archive builder owns this inode. Opening a review only needs a shared
    // lock and must never ask macOS for permission to write to the archive.
    NSFileHandle *lockHandle=readExistingLock(lockURL);
    int lock=lockHandle?lockHandle.fileDescriptor:-1;
    @try {
        if (!sameRegularFile(lockURL,lock) || flock(lock, LOCK_SH | LOCK_NB) < 0)
            return failure(error, @"the review index is locked or unavailable. try again.");
        if(!folderUnchanged(_tools,&toolsInfo)||!sameRegularFile(lockURL,lock))
            return failure(error,@"the review folder changed. reopen before continuing.");
        int fd=openStorageFile(workflowURL,O_RDONLY);
        NSArray *rounds = nil;
        if (fd >= 0) {
            struct stat meta;
            if (!sameRegularFile(workflowURL,fd) || fstat(fd,&meta)<0 || meta.st_size < 1 || meta.st_size > 16000000) {
                close(fd);
                return failure(error, @"could not verify the current review round.");
            }
            NSFileHandle *handle = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
            NSData *bytes = [handle readDataToEndOfFileAndReturnError:nil];
            [handle closeFile];
            id workflow = bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
            id records = [workflow isKindOfClass:NSDictionary.class] ? workflow[@"records"] : nil;
            if (![records isKindOfClass:NSDictionary.class]) return failure(error, @"could not verify the current review round.");
            id record = records[_archiveKey];
            if (record && ![record isKindOfClass:NSDictionary.class]) return failure(error, @"could not verify the current review round.");
            id value = record[@"native_rounds"];
            if (value && ![value isKindOfClass:NSArray.class]) return failure(error, @"could not verify the current review round.");
            rounds = value;
        } else if (errno != ENOENT) return failure(error, @"could not verify the current review round.");
        NSString *assignment = [_key substringToIndex:27];
        if (![ReviewDraftKey(@{@"review_key":assignment,@"native_rounds":rounds ?: @[]}) isEqual:_key])
            return failure(error, @"a different review round is active. this draft is read-only; save unsaved edits as a backup.");
        if(!folderUnchanged(_tools,&toolsInfo)||!sameRegularFile(lockURL,lock))
            return failure(error,@"the review folder changed. reopen before continuing.");
        return operation(error);
    } @finally {
        [lockHandle closeFile];
    }
}

- (BOOL)isCurrentRound {
    return [self withCurrentRound:^BOOL(__unused NSError **innerError) { return YES; } error:nil];
}

// Keep the lock on a separate inode because each commit replaces the json file.
- (BOOL)withLockedFile:(BOOL (^)(NSURL *destination, NSData *bytes, NSError **error))operation error:(NSError **)error {
    if (!_key) return failure(error, @"invalid review key or archive location.");
    NSFileManager *manager = NSFileManager.defaultManager;
    struct stat toolsInfo,folderInfo;
    if(!folderIdentity(_tools,&toolsInfo))return failure(error,@"the archive tools folder must be a local directory.");
    if(!folderIdentity(_folder,&folderInfo)) {
        struct stat existing;
        NSString *folderPath=_folder.path.stringByStandardizingPath;
        if(lstat(folderPath.fileSystemRepresentation,&existing)==0 || errno!=ENOENT)
            return failure(error,@"the native draft folder must be a local directory.");
        if(![manager createDirectoryAtURL:_folder withIntermediateDirectories:NO
             attributes:@{NSFilePosixPermissions:@0700} error:error] && !folderIdentity(_folder,&folderInfo))return NO;
    }
    if(!folderIdentity(_folder,&folderInfo) || !folderUnchanged(_tools,&toolsInfo))
        return failure(error,@"could not verify the local draft folder.");
    NSURL *lockURL=[_folder URLByAppendingPathComponent:@".draft.lock" isDirectory:NO];
    NSURL *destination=[_folder URLByAppendingPathComponent:_filename isDirectory:NO];
    NSFileHandle *lockHandle=readExistingLock(lockURL);
    int lock=lockHandle?lockHandle.fileDescriptor:-1;
    if(lock<0){
        struct stat existing;
        if(lstat(lockURL.fileSystemRepresentation,&existing)<0 && errno==ENOENT)
            lock=openStorageFile(lockURL,O_RDWR|O_CREAT);
    }
    @try {
        if (!sameRegularFile(lockURL,lock)||flock(lock, LOCK_EX | LOCK_NB)<0)
            return failure(error, @"draft storage is busy or unavailable. try again.");
        if(!folderUnchanged(_folder,&folderInfo)||!folderUnchanged(_tools,&toolsInfo)||!sameRegularFile(lockURL,lock))
            return failure(error,@"the draft folder changed. reopen before continuing.");
        int file=openStorageFile(destination,O_RDONLY);
        if (file < 0) {
            if (errno == ENOENT) return operation(destination,nil,error);
            return failure(error, @"could not read the saved draft. check local file access.");
        }
        struct stat info;
        if (!sameRegularFile(destination,file) || fstat(file,&info)<0 ||
            info.st_size<1 || info.st_size>fileLimit) {
            close(file);
            return failure(error, @"the saved draft is not a readable, valid-sized file.");
        }
        NSFileHandle *handle = [[NSFileHandle alloc] initWithFileDescriptor:file closeOnDealloc:YES];
        NSData *bytes = [handle readDataToEndOfFileAndReturnError:error];
        [handle closeFile];
        if (!bytes.length || bytes.length != (NSUInteger)info.st_size)
            return failure(error, @"the existing draft is empty or incomplete. saving is blocked.");
        if(!folderUnchanged(_folder,&folderInfo)||!folderUnchanged(_tools,&toolsInfo)||!sameRegularFile(lockURL,lock))
            return failure(error,@"the draft folder changed. reopen before continuing.");
        return operation(destination,bytes,error);
    } @finally {
        if(lockHandle)[lockHandle closeFile];else if(lock>=0)close(lock);
    }
}

- (NSDictionary *)loadDraft:(NSError **)error {
    @synchronized (self) {
        [_keys resetBytesInRange:NSMakeRange(0,_keys.length)];
        _keys = nil;
        _salt = nil;
        _loadedBytes = nil;
        _current = nil;
        _versions = nil;
        _checkpoint = nil;
        _restoring = NO;
        BOOL loaded = [self withLockedFile:^BOOL(__unused NSURL *destination, NSData *bytes, NSError **error) {
            if (!bytes) {
                self->_versions = @[];
                return YES;
            }
            id envelope = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
            if ([envelope isKindOfClass:NSDictionary.class] && [envelope[@"format"] isEqual:@3]) {
                NSData *salt = decodeField(envelope[@"salt"]);
                if ([envelope count]!=3 || salt.length!=saltSize || ![envelope[@"sealed"] isKindOfClass:NSString.class] ||
                    [envelope[@"sealed"] length]<88)
                    return failure(error,@"the protected draft is incomplete. saving is blocked.");
                self->_salt = salt;
                self->_loadedBytes = bytes;
                return failure(error,@"unlock this draft with its passphrase.");
            }
            NSDictionary *document = bytes.length<=plainLimit ? validDocument(envelope,self->_key) : nil;
            if (!document) return failure(error,@"the draft or history is damaged or belongs to another review. saving is blocked.");
            self->_loadedBytes = bytes;
            self->_current = document[@"current"];
            self->_versions = document[@"history"];
            return YES;
        } error:error];
        if (!loaded) return nil;
        return _current[@"draft"] ?: @{};
    }
}

// Read-only earlier rounds may be unlocked, but every write always goes
// through withCurrentRound. Recheck both the round and the exact file after
// deriving keys, without holding the archive lock during the expensive step.
- (BOOL)withUnchangedDraft:(BOOL (^)(NSURL *, NSError **))operation writing:(BOOL)writing error:(NSError **)error {
    BOOL (^check)(NSError **) = ^BOOL(NSError **innerError) {
        return [self withLockedFile:^BOOL(NSURL *destination, NSData *bytes, NSError **issue) {
            if (bytes != self->_loadedBytes && ![bytes isEqualToData:self->_loadedBytes])
                return failure(issue,@"another window changed this draft. keep your edits and reopen before saving.");
            return operation(destination,issue);
        } error:innerError];
    };
    return writing || _archiveKey ? [self withCurrentRound:check error:error] : check(error);
}

- (NSDictionary *)unlockWithPassphrase:(NSString *)password error:(NSError **)error {
    @synchronized (self) {
        if (!_salt || _keys || !_loadedBytes) {
            failure(error,@"open a locked draft before unlocking.");
            return nil;
        }
        NSMutableData *keys = backupKeys(password,_salt);
        NSData *plain = openProtectedBytes(_loadedBytes,keys,_key,_salt);
        NSDictionary *document = parseDocument(plain,_key);
        if (!document) {
            [keys resetBytesInRange:NSMakeRange(0,keys.length)];
            failure(error,@"the passphrase is incorrect or this draft could not be verified.");
            return nil;
        }
        BOOL ok = [self withUnchangedDraft:^BOOL(__unused NSURL *destination, __unused NSError **issue) {
            self->_keys = keys;
            self->_current = document[@"current"];
            self->_versions = document[@"history"];
            return YES;
        } writing:NO error:error];
        if (!ok) [keys resetBytesInRange:NSMakeRange(0,keys.length)];
        return ok ? _current[@"draft"] : nil;
    }
}

static BOOL commit(NSURL *destination, NSData *data, NSError **error) {
    NSURL *folder=destination.URLByDeletingLastPathComponent;
    struct stat folderInfo;
    if(!data.length || data.length>fileLimit || !folderIdentity(folder,&folderInfo))
        return failure(error,@"the draft is too large or the storage folder is unavailable.");
    NSURL *temporary=[folder URLByAppendingPathComponent:[@"." stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:NO];
    int file=openStorageFile(temporary,O_WRONLY|O_CREAT|O_EXCL);
    if(file<0)return failure(error,@"could not create a private draft file.");
    NSFileHandle *handle=[[NSFileHandle alloc] initWithFileDescriptor:file closeOnDealloc:YES];
    BOOL written=[handle writeData:data error:error] && [handle synchronizeAndReturnError:error];
    if(written)written=folderUnchanged(folder,&folderInfo) && sameRegularFile(temporary,file);
    BOOL closed=[handle closeAndReturnError:error];
    if(written && closed && folderUnchanged(folder,&folderInfo) &&
       rename(temporary.fileSystemRepresentation,destination.fileSystemRepresentation)==0)return YES;
    if(folderUnchanged(folder,&folderInfo))unlink(temporary.fileSystemRepresentation);
    return failure(error,@"could not save the draft. check available space and file access.");
}

static NSDictionary *draftEntry(NSDictionary *draft, NSDate *date) {
    NSString *label = [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle
                                                      timeStyle:NSDateFormatterMediumStyle];
    return @{@"id":NSUUID.UUID.UUIDString.lowercaseString, @"label":label, @"draft":draft};
}

- (BOOL)protectWithPassphrase:(NSString *)password error:(NSError **)error {
    @synchronized (self) {
        if (!_versions || _salt || !_archiveKey) return failure(error,@"open an unprotected current draft first.");
        if (password.length<12) return failure(error,@"use at least 12 characters.");
        NSMutableData *salt = [NSMutableData dataWithLength:saltSize];
        if (SecRandomCopyBytes(kSecRandomDefault,saltSize,salt.mutableBytes)!=errSecSuccess)
            return failure(error,@"could not create fresh protection. no change was made.");
        NSMutableData *keys = backupKeys(password,salt);
        NSData *plain = _loadedBytes;
        NSDictionary *entry = _current ?: draftEntry(@{},NSDate.date);
        if (!plain) {
            NSDictionary *document = @{@"format":@1,@"key":_key,@"current":entry,@"history":_versions};
            plain = [NSJSONSerialization dataWithJSONObject:document options:0 error:error];
        }
        NSData *encoded = protectedBytes(plain,keys,_key,salt);
        if (!encoded || ![openProtectedBytes(encoded,keys,_key,salt) isEqualToData:plain]) {
            [keys resetBytesInRange:NSMakeRange(0,keys.length)];
            return failure(error,@"could not verify encryption. no change was made.");
        }
        BOOL ok = [self withUnchangedDraft:^BOOL(NSURL *destination, NSError **issue) {
            if (!commit(destination,encoded,issue)) return NO;
            self->_loadedBytes = encoded;
            self->_current = entry;
            self->_salt = salt;
            self->_keys = keys;
            return YES;
        } writing:YES error:error];
        if (!ok) [keys resetBytesInRange:NSMakeRange(0,keys.length)];
        return ok;
    }
}

- (BOOL)removeProtectionWithPassphrase:(NSString *)password error:(NSError **)error {
    @synchronized (self) {
        if (!_versions || !_keys || !_salt || !_archiveKey) return failure(error,@"unlock this current draft first.");
        NSMutableData *keys = backupKeys(password,_salt);
        NSData *plain = openProtectedBytes(_loadedBytes,keys,_key,_salt);
        [keys resetBytesInRange:NSMakeRange(0,keys.length)];
        NSDictionary *document = parseDocument(plain,_key);
        if (![document[@"current"] isEqual:_current] || ![document[@"history"] isEqual:_versions])
            return failure(error,@"the passphrase is incorrect or this draft could not be verified.");
        return [self withUnchangedDraft:^BOOL(NSURL *destination, NSError **issue) {
            if (!commit(destination,plain,issue)) return NO;
            self->_loadedBytes = plain;
            [self->_keys resetBytesInRange:NSMakeRange(0,self->_keys.length)];
            self->_keys = nil;
            self->_salt = nil;
            return YES;
        } writing:YES error:error];
    }
}

- (BOOL)saveDraft:(NSDictionary *)draft error:(NSError **)error {
    @synchronized (self) {
        if (!_versions || (_salt && !_keys)) return failure(error,@"load and unlock the review before saving.");
        if (![draft isKindOfClass:NSDictionary.class] || ![NSJSONSerialization isValidJSONObject:draft])
            return failure(error, @"invalid review draft.");
        return [self withUnchangedDraft:^BOOL(NSURL *destination, NSError **issue) {
            if ([draft isEqual:self->_current[@"draft"]]) return YES;
            NSDate *now = NSDate.date;
            NSMutableArray *versions = [self->_versions mutableCopy];
            BOOL checkpoint = self->_current && (self->_restoring || !self->_checkpoint ||
                [now timeIntervalSinceDate:self->_checkpoint] >= checkpointInterval);
            if (checkpoint) {
                [versions insertObject:self->_current atIndex:0];
                if (versions.count > historyLimit) [versions removeLastObject];
            }
            NSDictionary *entry = draftEntry(draft,now);
            NSDictionary *document = @{@"format":@1, @"key":self->_key, @"current":entry, @"history":versions};
            NSData *plain = [NSJSONSerialization dataWithJSONObject:document
                                    options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:issue];
            if (!plain) return NO;
            NSDictionary *checked = parseDocument(plain,self->_key);
            if (!checked) return failure(issue,@"the draft is invalid or too large. no change was made.");
            NSData *encoded = self->_salt ? protectedBytes(plain,self->_keys,self->_key,self->_salt) : plain;
            if (!encoded) return failure(issue,@"encryption failed. the last saved draft was kept.");
            if (!commit(destination,encoded,issue)) return NO;
            self->_loadedBytes = encoded;
            self->_current = checked[@"current"];
            self->_versions = versions;
            if (checkpoint) self->_checkpoint = now;
            self->_restoring = NO;
            return YES;
        } writing:YES error:error];
    }
}

- (NSString *)lastSavedLabel {
    @synchronized (self) {
        id label=_current[@"label"];
        return [label isKindOfClass:NSString.class] ? label : @"";
    }
}

- (NSArray *)history {
    @synchronized (self) {
        NSMutableArray *items = [NSMutableArray array];
        for (NSDictionary *entry in _versions) [items addObject:@{@"id":entry[@"id"], @"label":entry[@"label"]}];
        return items;
    }
}

- (NSDictionary *)previewVersion:(NSString *)identifier {
    @synchronized (self) {
        for(NSDictionary *entry in _versions)if([entry[@"id"] isEqual:identifier])return entry;
        return nil;
    }
}

- (NSDictionary *)version:(NSString *)identifier {
    @synchronized (self) {
        for (NSDictionary *entry in _versions) {
            if ([entry[@"id"] isEqual:identifier]) {
                _restoring = YES;
                return entry[@"draft"];
            }
        }
        return nil;
    }
}
@end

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

// Backup v1: random 16-byte salt || IV || ciphertext || MAC. The salt is
// bound through key derivation. No account or review identifiers in plaintext.
static NSString *const backupDomain = @"portable-backup-v1";

static NSMutableData *backupKeys(NSString *password, NSData *salt) {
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
