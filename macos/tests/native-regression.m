// Run through native-regression.sh on a Mac with a graphical login session.
// Never use the active archive or the real Referee application support folder.
#import <Cocoa/Cocoa.h>
#import <CoreText/CoreText.h>
#import <PDFKit/PDFKit.h>
#import <sys/file.h>
#import <unistd.h>
#import "drafts.h"
#import "evidence.h"
#import "reader.h"

static NSString *const archiveKey = @"fictional:contents:2026";
static NSString *const baseKey = @"pr-427a9f2d825e72d148712ad1"; // SHA-256 prefix of archiveKey
static NSString *const fixturePassword = @"fictional protection phrase only";
static NSUInteger checks;

static void check(BOOL condition, NSString *what) {
    if (!condition) {
        fprintf(stderr, "failed: %s\n", what.UTF8String);
        exit(1);
    }
    checks++;
}

static NSURL *child(NSURL *parent, NSString *name) {
    return [parent URLByAppendingPathComponent:name];
}

static ReviewDraftStore *store(NSURL *root, NSString *key) {
    return [[ReviewDraftStore alloc] initWithRoot:root key:key archiveKey:archiveKey];
}

static ReviewKeptPDFs *library(NSURL *root) {
    return [[ReviewKeptPDFs alloc] initWithArchive:root
        row:@{@"key":archiveKey, @"workflow":@{@"review_key":baseKey}, @"title":@"Fictional methods test"}];
}

static NSData *pdf(NSString *claim) {
    // A readable title, a graphics-only page and one searchable methods claim.
    NSMutableData *data = [NSMutableData data];
    CGDataConsumerRef out = CGDataConsumerCreateWithCFData((__bridge CFMutableDataRef)data);
    CGRect bounds = CGRectMake(0,0,612,792);
    CGContextRef context = CGPDFContextCreate(out, &bounds, NULL);
    CGDataConsumerRelease(out);
    for (NSString *text in @[@"Fictional example", @"", claim]) {
        CGPDFContextBeginPage(context, NULL);
        if (text.length) {
            NSAttributedString *lineText = [[NSAttributedString alloc] initWithString:text
                attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13]}];
            CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)lineText);
            CGContextSetTextPosition(context, 35, 715);
            CTLineDraw(line, context);
            CFRelease(line);
        } else {
            CGContextFillRect(context, CGRectMake(50,50,45,45));
        }
        CGPDFContextEndPage(context);
    }
    CGPDFContextClose(context);
    CGContextRelease(context);
    return data;
}

static void waitUntil(BOOL (^finished)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
    while (!finished() && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    check(finished(), @"asynchronous reader operation completed");
}

// The sandboxed command-line process lacks a working PDFTileSurface. Exercise
// PDFDocument and the production reader, substituting only the rendering surface.
// Set REFEREE_TEST_RENDER=1 in a graphical test session to use the real PDFView.
@interface PageSurface : NSObject
@property (nonatomic) PDFDocument *document;
@property PDFPage *currentPage;
@property BOOL hidden, autoScales;
@end

@implementation PageSurface
- (void)setDocument:(PDFDocument *)document {
    _document = document;
    self.currentPage = document.pageCount ? [document pageAtIndex:0] : nil;
}
- (void)goToPage:(PDFPage *)page {
    check(page.document == self.document, @"reader navigated within the loaded document");
    self.currentPage = page;
}
- (BOOL)canGoToPreviousPage { return NO; }
- (BOOL)canGoToNextPage { return NO; }
- (void)clearSelection {}
@end

@interface ReviewReader (TestSetup)
- (void)buildControls;
@end
@interface TestReader : ReviewReader
@end
@implementation TestReader
- (void)buildControls {
    [super buildControls];
    if (![NSProcessInfo.processInfo.environment[@"REFEREE_TEST_RENDER"] isEqual:@"1"])
        [self setValue:[PageSurface new] forKey:@"pdf"];
}
@end

static ReviewReader *reader(NSURL *root, NSArray *files, ReviewKeptPDFs *kept) {
    ReviewReader *view = [[TestReader alloc] initWithRoot:root sources:files];
    [view configureKeptPDFs:kept];
    [view restorePaths:@[]];
    [view layoutSubtreeIfNeeded];
    return view;
}

static void follow(ReviewReader *view, NSDictionary *pin, BOOL expected) {
    NSDictionary *before = view.pinCurrentPage;
    __block NSString *result;
    [view openPinnedPage:pin completion:^(NSString *message) { result = message; }];
    waitUntil(^BOOL{ return result != nil; });
    if (expected) {
        check([result hasPrefix:@"opened pinned page"], @"exact version was opened");
        NSDictionary *current = view.pinCurrentPage;
        check([current[@"sha256"] isEqual:pin[@"sha256"]] && [current[@"page"] isEqual:pin[@"page"]],
              @"reader landed on the original physical page and exact bytes");
    } else {
        check(![result hasPrefix:@"opened pinned page"], @"missing or invalid pin was refused");
        check([before isEqual:view.pinCurrentPage] || (!before && !view.pinCurrentPage),
              @"refusal preserved the previously displayed document and page");
    }
}

static void prepare(NSURL *root) {
    NSURL *tools = child(root,@"index tools");
    check([NSData.data writeToURL:child(tools,@".index.lock") atomically:NO], @"create fictional index lock");
    NSData *paper = pdf(@"Methods. We randomly assigned individual students to treatment.");
    NSData *supplement = pdf(@"Appendix. We randomly assigned classrooms to treatment.");
    check([paper writeToURL:child(root,@"paper.pdf") atomically:YES] &&
          [supplement writeToURL:child(root,@"supplement.pdf") atomically:YES], @"create fictional files");
    ReviewReader *view = reader(root, @[@{@"path":@"paper.pdf"}, @{@"path":@"supplement.pdf"}], nil);
    [view showPage:3];
    NSDictionary *pin = view.pinCurrentPage;
    check(pin.count == 3 && [pin[@"page"] isEqual:@3] && [pin[@"label"] isEqual:@"paper.pdf"] &&
          [pin[@"sha256"] length] == 64, @"capture physical page without storing excerpts or paths");

    __block NSDictionary *matches;
    [view linkedEvidenceForQuestion:@"What was the unit of allocation?" hint:@"" phrase:@""
        completion:^(NSDictionary *result) { matches = result; }];
    waitUntil(^BOOL{ return matches != nil; });
    check([matches[@"coverage"] count] == 2 && [matches[@"leads"] count] == 2, @"one local search returned both sources");
    check([NSSet setWithArray:[matches[@"leads"] valueForKeyPath:@"pin.sha256"]].count == 2,
          @"candidate links cover two distinct PDF versions");
    for (NSDictionary *entry in matches[@"coverage"]) {
        check([entry[@"readable"] isEqual:@2] && [entry[@"emptyPages"] isEqual:@[@2]] &&
              [entry[@"totalPages"] isEqual:@3], @"graphics-only page distinguished from readable pages");
    }
    for (NSDictionary *hit in matches[@"leads"]) {
        BOOL manuscript = [hit[@"pin"][@"sha256"] isEqual:pin[@"sha256"]];
        check([hit[@"text"] containsString:manuscript ? @"students" : @"classrooms"] &&
              [hit[@"pin"][@"page"] isEqual:@3], @"claim, document and page are paired");
        follow(view,hit[@"pin"],YES);
    }
    ReviewKeptPDFs *kept = library(root);
    NSDictionary *copy = [kept keep:paper label:@"paper.pdf" error:nil];
    check([copy[@"hash"] isEqual:pin[@"sha256"]], @"kept bytes match pin");
    check([[kept keep:paper label:@"duplicate.pdf" error:nil][@"hash"] isEqual:copy[@"hash"]] &&
          kept.copies.count == 1, @"duplicate bytes reused");
    NSDictionary *second = [kept keep:supplement label:@"paper.pdf" error:nil];
    check(kept.copies.count == 2 && ![second[@"hash"] isEqual:copy[@"hash"]],
          @"same-name different bytes are separate versions");
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:copy[@"path"] error:nil];
    check([attrs[NSFilePosixPermissions] unsignedIntValue] == 0600, @"private file permissions");

    ReviewDraftStore *edit = store(root, baseKey), *other = store(root, baseKey);
    check([edit isCurrentRound] && [[edit loadDraft:nil] isEqual:@{}] && [[other loadDraft:nil] isEqual:@{}],
          @"two windows opened the initial round");
    NSDictionary *draft = @{@"notes":@{@"core-1":@{@"pagePin":pin, @"text":@"Örnek — check the unit of allocation."}},
        @"author":@"Fictional public report.", @"editor":@"Fictional editor note."};
    check([edit saveDraft:draft error:nil] && edit.lastSavedLabel.length, @"save multilingual draft with pin");
    check(![other saveDraft:@{@"text":@"stale"} error:nil], @"stale window rejected");
    check([[other loadDraft:nil] isEqual:draft], @"rejected stale save left original intact");
    // A separate fictional archive exercises encryption across a true process restart,
    // alongside the existing plaintext draft and its unchanged key.
    NSURL *protectedRoot = child(root,@"protected");
    NSURL *protectedTools = child(protectedRoot,@"index tools");
    check([NSFileManager.defaultManager createDirectoryAtURL:protectedTools withIntermediateDirectories:YES
                                                attributes:nil error:nil] &&
          [NSData.data writeToURL:child(protectedTools,@".index.lock") atomically:NO], @"create protected fixture");
    ReviewDraftStore *protected = store(protectedRoot,baseKey);
    check([[protected loadDraft:nil] isEqual:@{}] && [protected protectWithPassphrase:fixturePassword error:nil],
          @"protect a new review before adding content");
    check([protected saveDraft:draft error:nil] && protected.isProtected && !protected.needsUnlock,
          @"save the same page pin into a protected draft");

    check([NSFileManager.defaultManager moveItemAtURL:child(root,@"paper.pdf") toURL:child(root,@"moved.pdf") error:nil] &&
          [supplement writeToURL:child(root,@"paper.pdf") atomically:YES], @"replace original with another version");
}

static void testRecovery(NSURL *root, ReviewDraftStore *edit, NSDictionary *draft) {
    NSDictionary *revised = @{@"author":@"Revised public text.", @"editor":@"Revised confidential text."};
    check([edit saveDraft:revised error:nil] && edit.history.count == 1, @"first save after restart creates a checkpoint");
    NSString *checkpoint = edit.history.firstObject[@"id"];
    check([[edit previewVersion:checkpoint][@"draft"] isEqual:draft], @"checkpoint preview shows prior state");
    check([[store(root,baseKey) loadDraft:nil] isEqual:revised], @"preview is read-only");
    check([edit saveDraft:[edit version:checkpoint] error:nil] &&
          [[store(root,baseKey) loadDraft:nil] isEqual:draft], @"restore checkpoint and reopen");
    check([[edit previewVersion:edit.history.firstObject[@"id"]][@"draft"] isEqual:revised],
          @"pre-restore state retained");
    [edit checkpointBeforeNextSave];
    check([edit saveDraft:revised error:nil] && edit.history.count == 3,
          @"explicit checkpoint works inside autosave interval");
    check([edit saveDraft:draft error:nil] && edit.history.count == 3,
          @"ordinary autosave does not duplicate checkpoints");
    NSData *plain = [NSJSONSerialization dataWithJSONObject:draft options:0 error:nil];
    NSString *password = @"fictional phrase for test only";
    NSData *sealed = SealReviewBackup(plain,password);
    check([OpenReviewBackup(sealed,password) isEqual:plain], @"encrypted portable recovery");
    check(!OpenReviewBackup(sealed,@"incorrect"), @"wrong backup passphrase refused");
    NSMutableData *tampered = [sealed mutableCopy];
    ((uint8_t *)tampered.mutableBytes)[20] ^= 1;
    check(!OpenReviewBackup(tampered,password), @"damaged backup refused");
}

static void testRounds(NSURL *root, ReviewDraftStore *edit, NSDictionary *draft) {
    NSURL *tools = child(root,@"index tools");
    for (NSString *name in @[@".index.lock", @"native drafts/.draft.lock"]) {
        int fd = open(child(tools,name).fileSystemRepresentation,O_RDONLY);
        check(fd >= 0 && flock(fd,LOCK_EX|LOCK_NB) == 0, @"hold lock");
        check(![edit saveDraft:@{@"author":@"busy"} error:nil], @"write blocked by existing lock");
        close(fd);
        check([[store(root,baseKey) loadDraft:nil] isEqual:draft], @"blocked write preserves draft");
    }
    NSDictionary *round = @{@"id":@"0123456789abcdef01234567", @"opened_at":@"2026-01-02T12:00:00Z"};
    NSDictionary *workflow = @{@"review_key":baseKey, @"native_rounds":@[round]};
    NSDictionary *change = @{@"records":@{archiveKey:workflow}};
    NSData *json = [NSJSONSerialization dataWithJSONObject:change options:0 error:nil];
    check([json writeToURL:child(tools,@"review workflow.json") atomically:YES], @"reopen as a new round");
    check(!edit.isCurrentRound && ![edit saveDraft:@{} error:nil], @"old round window cannot save");
    ReviewDraftStore *next = store(root,ReviewDraftKey(workflow));
    check(next.isCurrentRound && [[next loadDraft:nil] isEqual:@{}], @"new round starts empty");
    check([next saveDraft:@{@"author":@"Round two"} error:nil], @"new round can save");
    ReviewDraftStore *prior = [[ReviewDraftStore alloc] initWithRoot:root key:baseKey];
    check([[prior loadDraft:nil] isEqual:draft] && ![prior saveDraft:@{} error:nil], @"prior report remains read-only");
    check(!ReviewDraftKey(@{@"review_key":baseKey, @"native_rounds":@[round,round]}),
          @"duplicate round identifiers rejected");
    NSURL *draftURL = child(child(tools, @"native drafts"), [ReviewDraftKey(workflow) stringByAppendingPathExtension:@"json"]);
    NSData *damaged = [@"incomplete" dataUsingEncoding:NSUTF8StringEncoding];
    check([damaged writeToURL:draftURL atomically:YES], @"simulate incomplete new-round draft");
    check(![next loadDraft:nil] && ![next saveDraft:@{} error:nil] &&
          [[NSData dataWithContentsOfURL:draftURL] isEqual:damaged],
          @"damaged draft cannot be silently replaced");
    check([[prior loadDraft:nil] isEqual:draft], @"earlier draft survives damage in a later round");
}

static void reopen(NSURL *root) {
    ReviewDraftStore *edit = store(root,baseKey);
    NSDictionary *draft = [edit loadDraft:nil];
    NSDictionary *pin = draft[@"notes"][@"core-1"][@"pagePin"];
    check([pin[@"page"] isEqual:@3] && [draft[@"notes"][@"core-1"][@"text"] hasPrefix:@"Örnek"],
          @"fresh process reopened multilingual draft and page pin");
    ReviewDraftStore *protected = store(child(root,@"protected"),baseKey);
    check(![protected loadDraft:nil] && protected.isProtected && protected.needsUnlock &&
          !protected.history.count && ![protected saveDraft:@{} error:nil], @"new process starts locked");
    check(![protected unlockWithPassphrase:@"wrong passphrase" error:nil] && protected.needsUnlock,
          @"incorrect passphrase cannot unlock native draft");
    NSDictionary *unsealed = [protected unlockWithPassphrase:fixturePassword error:nil];
    check([unsealed isEqual:draft] && !protected.needsUnlock, @"protected and plaintext drafts agree after restart");
    ReviewKeptPDFs *kept = library(root);
    check([ReviewKeptPDFs savedRowsForArchive:root].count == 1 && kept.copies.count == 2,
          @"private collection rediscovered after restart");
    ReviewReader *view = reader(root,@[@{@"path":@"paper.pdf"}],nil);
    check(view.pinCurrentPage && ![view.pinCurrentPage[@"sha256"] isEqual:pin[@"sha256"]],
          @"replacement is a different readable version");
    follow(view,pin,NO);
    ReviewReader *copiesOnly = reader(root,@[],kept);
    follow(copiesOnly,unsealed[@"notes"][@"core-1"][@"pagePin"],YES);
    check(!copiesOnly.extraPaths.count, @"private paths stay out of attachment list");
    NSMutableDictionary *outOfRange = pin.mutableCopy;
    outOfRange[@"page"] = @4;
    follow(copiesOnly,outOfRange,NO);
    outOfRange[@"page"] = @YES;
    follow(copiesOnly,outOfRange,NO);
    [view restorePaths:@[child(root,@"moved.pdf").path]];
    follow(view,pin,YES);
    check([view.currentPath.lastPathComponent isEqual:@"moved.pdf"], @"relinked exact renamed original");
    check([kept remove:pin[@"sha256"] error:nil] && kept.copies.count == 1 &&
          [NSFileManager.defaultManager fileExistsAtPath:child(root,@"moved.pdf").path],
          @"removing private copy preserves original and other version");
    [copiesOnly refreshManagedFiles];
    follow(copiesOnly,pin,NO);
    NSDictionary *remaining = kept.copies.firstObject;
    NSData *different = [NSData dataWithContentsOfURL:child(root,@"moved.pdf")];
    check([different writeToFile:remaining[@"path"] atomically:NO], @"simulate a replaced private copy");
    [copiesOnly refreshManagedFiles];
    check(!copiesOnly.pinCurrentPage, @"damaged private copy cannot become a trusted page pin");
    follow(copiesOnly,pin,NO);
    testRecovery(root,edit,draft);
    testRounds(root,edit,draft);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        check(argc == 2, @"expected a test phase");
        NSString *home = NSProcessInfo.processInfo.environment[@"CFFIXED_USER_HOME"];
        NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                            inDomains:NSUserDomainMask].firstObject;
        check([home hasPrefix:@"/tmp/referee-native-"] && [home.stringByDeletingLastPathComponent isEqual:@"/tmp"] &&
              [support.path.stringByResolvingSymlinksInPath isEqual:
                  [home.stringByResolvingSymlinksInPath stringByAppendingPathComponent:@"Library/Application Support"]],
              @"application support directory must be inside isolated test home");
        NSURL *root = [NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"fixture"] isDirectory:YES];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSString *phase = @(argv[1]);
        if ([phase isEqual:@"prepare"]) prepare(root);
        else if ([phase isEqual:@"reopen"]) reopen(root);
        else check(NO,@"unknown phase");
        printf("native %s passed (%lu checks)\n", argv[1], (unsigned long)checks);
    }
    return 0;
}
