"""Exercise draft encryption with fictional data and a process-only mock keychain."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


APP = Path(__file__).resolve().parents[1] / "Index Tools/Mac App"
HARNESS = r"""
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <assert.h>

static NSData *stored;
static BOOL locked;
static OSStatus fakeRead(CFDictionaryRef query, CFTypeRef *value) {
    if (locked) return errSecInteractionNotAllowed;
    if (!stored) return errSecItemNotFound;
    *value = CFBridgingRetain(stored);
    return errSecSuccess;
}
static OSStatus fakeCreate(CFDictionaryRef item, CFTypeRef *unused) {
    if (locked) return errSecInteractionNotAllowed;
    if (stored) return errSecDuplicateItem;
    stored = [((__bridge NSDictionary *)item)[(id)kSecValueData] copy];
    return errSecSuccess;
}
#define SecItemCopyMatching fakeRead
#define SecItemAdd fakeCreate
#import "drafts.m"

static NSData *changed(NSData *source, NSUInteger index) {
    NSMutableData *copy = [source mutableCopy];
    ((uint8_t *)copy.mutableBytes)[index] ^= 1;
    return copy;
}

static void testCheckpoints(NSURL *root, NSString *key, NSURL *path) {
    ReviewDraftStore *writer = [[ReviewDraftStore alloc] initWithRoot:root key:key];
    ReviewDraftStore *other = [[ReviewDraftStore alloc] initWithRoot:root key:key];
    NSDictionary *first = @{@"text":@"Initial fictional review"};
    NSDictionary *typed = @{@"text":@"First follow-up"};
    NSDictionary *recent = @{@"text":@"Last manual changes before replacement"};
    NSDictionary *replacement = @{@"text":@"Imported fictional review"};
    assert([writer loadDraft:nil]);
    [writer checkpointBeforeNextSave];
    assert([writer saveDraft:first error:nil] && writer.history.count == 0);
    assert([writer saveDraft:typed error:nil] && writer.history.count == 1);
    // Inspecting a version and cancelling a restore must not displace a checkpoint.
    assert([[writer version:writer.history[0][@"id"]] isEqual:first]);
    assert([writer saveDraft:recent error:nil] && writer.history.count == 1);
    assert([[other loadDraft:nil] isEqual:recent]);

    NSData *before = [NSData dataWithContentsOfURL:path];
    [writer checkpointBeforeNextSave];
    locked = YES;
    assert(![writer saveDraft:replacement error:nil] && writer.history.count == 1);
    assert([[NSData dataWithContentsOfURL:path] isEqual:before]);
    locked = NO;
    assert([writer saveDraft:replacement error:nil] && writer.history.count == 2);
    assert([[writer version:writer.history[0][@"id"]] isEqual:recent]);
    NSData *after = [NSData dataWithContentsOfURL:path];
    NSString *json = [[NSString alloc] initWithData:after encoding:NSUTF8StringEncoding];
    assert(json && ![json containsString:@"Last manual"] && ![json containsString:@"Imported fictional"]);

    [other checkpointBeforeNextSave];
    assert(![other saveDraft:first error:nil]);
    assert([[NSData dataWithContentsOfURL:path] isEqual:after]);
    assert([[other loadDraft:nil] isEqual:replacement] && other.history.count == 2);
    assert([[other version:other.history[0][@"id"]] isEqual:recent]);

    // Repeated requests coalesce. A no-op consumes the request without writing.
    [writer checkpointBeforeNextSave];
    assert([writer saveDraft:replacement error:nil] && writer.history.count == 2);
    assert([[NSData dataWithContentsOfURL:path] isEqual:after]);
    assert([writer saveDraft:typed error:nil] && writer.history.count == 2);
    for (NSUInteger i = 0; i < 10; ++i) {
        [writer checkpointBeforeNextSave];
        [writer checkpointBeforeNextSave];
        assert([writer saveDraft:@{@"revision":@(i)} error:nil]);
        assert(writer.history.count == MIN(i + 3, 8));
    }
    assert([[other loadDraft:nil][@"revision"] isEqual:@9] && other.history.count == 8);
    assert([[other version:other.history[0][@"id"]][@"revision"] isEqual:@8]);
    assert([[other version:other.history[7][@"id"]][@"revision"] isEqual:@1]);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSURL *root = [NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
        NSString *key = @"pr-0123456789abcdef01234567";
        NSString *other = @"pr-abcdefabcdefabcdefabcdef";
        NSURL *folder = [root URLByAppendingPathComponent:@"Index Tools/native drafts"];
        NSURL *path = [folder URLByAppendingPathComponent:[key stringByAppendingPathExtension:@"json"]];
        if (argc > 2) {
            testCheckpoints(root, key, path);
            return 0;
        }
        NSURL *second = [folder URLByAppendingPathComponent:[other stringByAppendingPathExtension:@"json"]];
        NSDictionary *first = @{@"text":@"fictional draft"};
        NSDictionary *next = @{@"text":@"edited notes"};
        NSDictionary *edit = @{@"text":@"another edit"};
        ReviewDraftStore *a = [[ReviewDraftStore alloc] initWithRoot:root key:key];
        ReviewDraftStore *b = [[ReviewDraftStore alloc] initWithRoot:root key:key];
        NSError *err = nil;
        assert([a loadDraft:&err] && !stored);
        locked = YES;
        assert(![a saveDraft:first error:&err] && err && ![NSData dataWithContentsOfURL:path]);
        locked = NO;
        assert([a saveDraft:first error:nil] && stored.length == 64);
        assert([[b loadDraft:nil] isEqual:first]);
        assert([a saveDraft:next error:nil]);
        assert(![b saveDraft:edit error:nil]);
        assert([[b loadDraft:nil] isEqual:next]);
        assert(b.history.count == 1 && [[b version:b.history[0][@"id"]] isEqual:first]);
        NSData *bytes = [NSData dataWithContentsOfURL:path];
        NSString *json = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
        assert(![json containsString:@"fictional"] && ![json containsString:@"edited"] && ![json containsString:key]);
        NSData *keys = stored;
        stored = nil;
        assert(![a saveDraft:edit error:nil] && ![b loadDraft:nil] && !stored);
        stored = changed(keys, 45);
        assert(![b loadDraft:nil] && ![a saveDraft:edit error:nil]);
        stored = keys;
        assert([[NSData dataWithContentsOfURL:path] isEqual:bytes]);
        assert([bytes writeToURL:second atomically:YES]);
        ReviewDraftStore *c = [[ReviewDraftStore alloc] initWithRoot:root key:other];
        assert(![c loadDraft:nil] && ![c saveDraft:edit error:nil]);
        NSDictionary *outer = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
        NSData *box = [[NSData alloc] initWithBase64EncodedString:outer[@"sealed"] options:0];
        for (NSNumber *n in @[@0, @16, @(box.length - 1)]) {
            assert(!decryptDraft(keys, key, changed(box,n.unsignedIntegerValue)));
        }
        NSDictionary *current = @{@"id":@"now", @"label":@"today", @"draft":next};
        NSDictionary *old = @{@"id":@"old", @"label":@"yesterday", @"draft":first};
        NSDictionary *legacy = @{@"key":key, @"format":@1, @"current":current, @"history":@[old]};
        NSData *plain = [NSJSONSerialization dataWithJSONObject:legacy options:0 error:nil];
        assert([plain writeToURL:path atomically:YES]);
        locked = YES;
        assert(![a loadDraft:nil] && ![a saveDraft:edit error:nil]);
        assert([[NSData dataWithContentsOfURL:path] isEqual:plain]);
        locked = NO;
        assert([[a loadDraft:nil] isEqual:next] && [[a version:@"old"] isEqual:first]);
        assert(![[NSData dataWithContentsOfURL:path] isEqual:plain]);
        assert([[b loadDraft:nil] isEqual:next] && [[b version:@"old"] isEqual:first]);
        NSString *password = @" sample šifre for testing ";
        NSData *backup = SealReviewBackup(plain, password);
        assert(backup && ![backup isEqual:SealReviewBackup(plain, password)]);
        stored = nil;
        assert([OpenReviewBackup(backup, password) isEqual:plain] && !stored);
        assert(!OpenReviewBackup(backup, @"wrong password"));
        assert(!OpenReviewBackup(changed(backup, 0), password));
        assert(!OpenReviewBackup(changed(backup, 25), password));
        assert(!OpenReviewBackup(changed(backup, backup.length - 1), password));
        assert(!SealReviewBackup(plain, @"") && !OpenReviewBackup([NSData data], password));
    }
    return 0;
}
"""


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "Mac build tools required")
class DraftVault(unittest.TestCase):
    def test_encrypted_history_and_portable_backup(self):
        self.run_harness()

    def test_explicit_replacement_checkpoints(self):
        self.run_harness("checkpoints")

    def run_harness(self, *args):
        with tempfile.TemporaryDirectory() as folder:
            harness = Path(folder) / "vault.m"
            binary = Path(folder) / "vault"
            harness.write_text(HARNESS, encoding="utf-8")
            subprocess.run(["xcrun", "clang", "-fobjc-arc", "-I", APP, "-framework", "Foundation",
                            "-framework", "Security", harness, "-o", binary], check=True)
            subprocess.run([binary, folder, *args], check=True)
