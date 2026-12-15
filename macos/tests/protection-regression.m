// Isolated fixture. The executable runs from a private temporary directory.
#import "drafts.h"
#import <sys/stat.h>
#import <unistd.h>

static int checks;
#define CHECK(expr) do { checks++; if (!(expr)) {fprintf(stderr,"failed at line %i: %s\n", __LINE__, #expr); return 1;} } while(0)

static NSData *readFile(NSURL *url) { return [NSData dataWithContentsOfURL:url]; }
static NSDictionary *decode(NSData *bytes) { return [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil]; }
static NSData *encode(NSDictionary *fields) { return [NSJSONSerialization dataWithJSONObject:fields options:0 error:nil]; }
static BOOL hidden(NSData *bytes) {
    NSString *json = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    return json && [decode(bytes)[@"format"] isEqual:@3] && ![json containsString:@"fictional"] &&
        ![json containsString:@"sensitive"] && ![json containsString:@"history"] && ![json containsString:@"secret"];
}
static ReviewDraftStore *openStore(NSURL *root, NSString *key) {
    return [[ReviewDraftStore alloc] initWithRoot:root key:key archiveKey:@"fixture"];
}

int main(void) {
    @autoreleasepool {
        NSFileManager *manager = NSFileManager.defaultManager;
        NSURL *temp = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]].URLByDeletingLastPathComponent;
        CHECK([temp.lastPathComponent hasPrefix:@"referee-protection."]);
        NSURL *root = [temp URLByAppendingPathComponent:@"fictional" isDirectory:YES];
        NSURL *tools = [root URLByAppendingPathComponent:@"index tools" isDirectory:YES];
        CHECK([manager createDirectoryAtURL:tools withIntermediateDirectories:YES attributes:nil error:nil]);
        CHECK([[NSData data] writeToURL:[tools URLByAppendingPathComponent:@".index.lock"] atomically:NO]);
        NSString *key = @"pr-0123456789abcdef01234567";
        NSString *otherKey = @"pr-0123456789abcdef01234568";
        NSString *password = @"secret · sensitive fictional passphrase";
        NSURL *dir = [tools URLByAppendingPathComponent:@"native drafts" isDirectory:YES];
        NSURL *file = [dir URLByAppendingPathComponent:[key stringByAppendingPathExtension:@"json"]];
        NSURL *otherFile = [dir URLByAppendingPathComponent:[otherKey stringByAppendingPathExtension:@"json"]];
        NSDictionary *first = @{@"text":@"fictional first draft", @"secret":@"confidential history"};
        NSDictionary *second = @{@"text":@"fictional second draft", @"secret":@"sensitive editor comments"};
        NSDictionary *third = @{@"text":@"fictional third draft", @"secret":@"private notes"};
        NSError *issue = nil;
        ReviewDraftStore *a = openStore(root,key);
        CHECK(![a protectWithPassphrase:password error:&issue]);
        CHECK([[a loadDraft:&issue] isEqual:@{}]);
        CHECK(![a protectWithPassphrase:@"short" error:&issue]);
        CHECK(!readFile(file));
        CHECK([a protectWithPassphrase:password error:&issue]);
        CHECK(a.isProtected && !a.needsUnlock);
        CHECK(hidden(readFile(file)));
        CHECK([a saveDraft:first error:&issue]);
        NSData *bytes = readFile(file);
        CHECK(hidden(bytes));
        struct stat st;
        CHECK(stat(file.fileSystemRepresentation,&st)==0 && (st.st_mode&0777)==0600);
        ReviewDraftStore *reopened = openStore(root,key);
        CHECK(![reopened loadDraft:&issue] && reopened.isProtected && reopened.needsUnlock);
        CHECK(![reopened saveDraft:third error:&issue]);
        CHECK([reopened history].count==0 && !reopened.lastSavedLabel.length);
        CHECK(![reopened unlockWithPassphrase:@"wrong" error:&issue] && reopened.needsUnlock);
        CHECK([readFile(file) isEqual:bytes]);
        CHECK([[reopened unlockWithPassphrase:password error:&issue] isEqual:first]);
        CHECK(!reopened.needsUnlock && reopened.isProtected);
        CHECK([reopened saveDraft:second error:&issue]);
        NSData *nextBytes = readFile(file);
        CHECK(hidden(nextBytes));
        CHECK([decode(nextBytes)[@"salt"] isEqual:decode(bytes)[@"salt"]]);
        CHECK(![[decode(nextBytes)[@"sealed"] substringToIndex:20] isEqual:[decode(bytes)[@"sealed"] substringToIndex:20]]);
        CHECK(![a saveDraft:third error:&issue]);
        CHECK(![a removeProtectionWithPassphrase:password error:&issue]);
        CHECK([readFile(file) isEqual:nextBytes]);
        [reopened checkpointBeforeNextSave];
        CHECK([reopened saveDraft:second error:&issue]);
        CHECK([reopened saveDraft:third error:&issue]);
        NSString *savedID = [reopened history][0][@"id"];
        CHECK([[reopened previewVersion:savedID][@"draft"] isEqual:second]);
        CHECK(hidden(readFile(file)));
        for(int i=0;i<9;i++){
            [reopened checkpointBeforeNextSave];
            CHECK([reopened saveDraft:@{@"fictional":@(i)} error:&issue]);
        }
        CHECK(reopened.history.count==8);
        CHECK(hidden(readFile(file)));
        NSArray *history = reopened.history;
        NSString *label = reopened.lastSavedLabel;
        ReviewDraftStore *b = openStore(root,key);
        CHECK(![b loadDraft:&issue] && b.needsUnlock);
        CHECK([[b unlockWithPassphrase:password error:&issue] isEqual:@{@"fictional":@8}]);
        CHECK([b.history isEqual:history] && [b.lastSavedLabel isEqual:label]);
        CHECK(![b removeProtectionWithPassphrase:@"invalid" error:&issue] && b.isProtected);
        CHECK([b removeProtectionWithPassphrase:password error:&issue] && !b.isProtected);
        NSData *plain = readFile(file);
        CHECK([decode(plain)[@"format"] isEqual:@1]);
        ReviewDraftStore *c = openStore(root,key);
        CHECK([[c loadDraft:&issue] isEqual:@{@"fictional":@8}] && !c.isProtected && !c.needsUnlock);
        CHECK([c.history isEqual:history]);
        CHECK([b protectWithPassphrase:password error:&issue]);
        NSData *again = readFile(file);
        CHECK(hidden(again) && ![decode(again)[@"salt"] isEqual:decode(bytes)[@"salt"]]);
        CHECK(![c protectWithPassphrase:password error:&issue]);
        CHECK(![c saveDraft:first error:&issue]);
        CHECK([readFile(file) isEqual:again]);
        // A copy pasted over another valid review file must never open, even with its passphrase.
        CHECK([again writeToURL:otherFile atomically:YES]);
        ReviewDraftStore *other = openStore(root,otherKey);
        CHECK(![other loadDraft:&issue] && other.needsUnlock);
        CHECK(![other unlockWithPassphrase:password error:&issue]);
        CHECK(![other saveDraft:first error:&issue]);
        // Tamper with the authenticated ciphertext, then restore the original.
        NSMutableDictionary *damaged = [decode(again) mutableCopy];
        NSMutableData *cipher = [[[NSData alloc] initWithBase64EncodedString:damaged[@"sealed"] options:0] mutableCopy];
        ((uint8_t *)cipher.mutableBytes)[16]^=1;
        damaged[@"sealed"] = [cipher base64EncodedStringWithOptions:0];
        ReviewDraftStore *stale = openStore(root,key);
        CHECK(![stale loadDraft:&issue] && stale.needsUnlock);
        CHECK([encode(damaged) writeToURL:file atomically:YES]);
        CHECK(![stale unlockWithPassphrase:password error:&issue] && stale.needsUnlock);
        CHECK(![stale loadDraft:&issue] && stale.needsUnlock);
        CHECK(![stale unlockWithPassphrase:password error:&issue] && stale.needsUnlock);
        CHECK(![stale saveDraft:third error:&issue]);
        CHECK([again writeToURL:file atomically:YES]);
        // A new native round makes older windows read-only. Read-only unlock still works.
        NSDictionary *round = @{@"id":@"0123456789abcdef01234567",@"opened_at":@"2026-01-01"};
        NSDictionary *workflow = @{@"records":@{@"fixture":@{@"native_rounds":@[round]}}};
        CHECK([encode(workflow) writeToURL:[tools URLByAppendingPathComponent:@"review workflow.json"] atomically:YES]);
        CHECK(![b removeProtectionWithPassphrase:password error:&issue]);
        CHECK(![b saveDraft:first error:&issue]);
        CHECK([readFile(file) isEqual:again]);
        ReviewDraftStore *past = [[ReviewDraftStore alloc] initWithRoot:root key:key];
        CHECK(![past loadDraft:&issue] && past.needsUnlock);
        CHECK([[past unlockWithPassphrase:password error:&issue] isEqual:@{@"fictional":@8}]);
        CHECK(![past removeProtectionWithPassphrase:password error:&issue]);
        CHECK(![past saveDraft:third error:&issue]);
        CHECK([readFile(file) isEqual:again]);
        printf("draft protection: %d checks passed\n",checks);
    }
    return 0;
}
