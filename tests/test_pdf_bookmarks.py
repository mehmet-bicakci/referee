"""Exercise the Mac reader with fictional PDFs and no external files or links."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


APP = Path(__file__).resolve().parents[1] / "Index Tools/Mac App"
HARNESS = r'''
#import "reader.m"

// Replace only PDFView's display surface in non-graphical test sessions.
// PDFKit still decodes actual files and the reader handles document selection.
@interface TestSurface : NSView
@property (nonatomic) PDFDocument *document;
@property PDFPage *currentPage;
@property BOOL autoScales;
@end

@implementation TestSurface
- (void)setDocument:(PDFDocument *)document {
    _document = document;
    self.currentPage = [document pageAtIndex:0];
}
- (void)goToPage:(PDFPage *)page { self.currentPage = page; }
- (BOOL)canGoToPreviousPage { return NO; }
- (BOOL)canGoToNextPage { return NO; }
- (void)clearSelection {}
@end

@interface TestReader : ReviewReader
@end

@implementation TestReader
- (void)buildControls {
    [super buildControls];
    self.pdf = (PDFView *)(id)[TestSurface new];
}
@end

static NSData *twoPages(int width) {
    NSMutableData *data = [NSMutableData data];
    CGDataConsumerRef sink = CGDataConsumerCreateWithCFData((__bridge CFMutableDataRef)data);
    CGRect bounds = CGRectMake(0, 0, width, 700);
    CGContextRef context = CGPDFContextCreate(sink, &bounds, NULL);
    for (int i = 0; i < 2; ++i) {
        CGPDFContextBeginPage(context, NULL);
        CGContextFillRect(context, CGRectMake(40, 50, 20 + i, 25));
        CGPDFContextEndPage(context);
    }
    CGPDFContextClose(context);
    CGContextRelease(context);
    CGDataConsumerRelease(sink);
    return data;
}

static NSString *follow(ReviewReader *reader, NSDictionary *item, BOOL interrupt) {
    __block NSString *result = nil;
    [reader openBookmark:item completion:^(NSString *message) {
        assert(NSThread.isMainThread && !result);
        result = message;
    }];
    if (interrupt) [reader showPage:1];
    NSDate *timeout = [NSDate dateWithTimeIntervalSinceNow:8];
    while (!result && timeout.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    assert(result.length);
    return result;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSURL *root = [NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
        NSString *first = [root.path stringByAppendingPathComponent:@"Paper.pdf"];
        NSString *second = [root.path stringByAppendingPathComponent:@"Supplement.PDF"];
        NSString *renamed = [root.path stringByAppendingPathComponent:@"Refiled.pdf"];
        NSData *original = twoPages(510), *other = twoPages(600);
        assert([original writeToFile:first atomically:YES] && [other writeToFile:second atomically:YES]);
        NSArray *sources = @[@{@"path":@"Paper.pdf"}, @{@"path":@"Supplement.PDF"}];
        ReviewReader *reader = [[TestReader alloc] initWithRoot:root sources:sources];
        assert(!reader.externalAllowed);
        [reader showPage:2];
        NSDictionary *item = reader.currentBookmark;
        assert(item.count == 3 && [item[@"label"] isEqual:@"Paper.pdf"] && [item[@"page"] isEqual:@2]);
        assert([item[@"sha256"] isEqual:bookmarkDigest(original)] && [item[@"sha256"] length] == 64);
        NSData *wire = [NSJSONSerialization dataWithJSONObject:item options:0 error:nil];
        item = [NSJSONSerialization JSONObjectWithData:wire options:0 error:nil];
        assert(validBookmark(item));

        // Replacing a file after loading must never relabel the displayed bytes.
        assert([other writeToFile:first atomically:YES]);
        assert([reader.currentBookmark isEqual:item]);
        assert([follow(reader, item, NO) containsString:@"unavailable"]);
        assert([reader.currentBookmark isEqual:item]);

        // Reopen from a fresh session. Only an explicitly linked copy may match.
        assert([original writeToFile:renamed atomically:YES]);
        reader = [[TestReader alloc] initWithRoot:root sources:sources];
        assert([follow(reader, item, NO) containsString:@"unavailable"]);
        [reader restorePaths:@[renamed]];
        __block int switched = 0;
        reader.onDocument = ^{ switched++; };
        assert([follow(reader, item, YES) containsString:@"changed"]);
        assert(switched == 0 && [reader.currentBookmark[@"page"] isEqual:@1]);
        assert([follow(reader, item, NO) containsString:@"opened"]);
        assert(switched == 1 && [reader.currentBookmark[@"page"] isEqual:@2]);
        assert([reader.currentBookmark[@"sha256"] isEqual:item[@"sha256"]]);
        assert([reader.currentBookmark[@"label"] isEqual:@"Refiled.pdf"]);
        assert(!reader.externalAllowed);
        [reader unlink:nil];
        assert([follow(reader, item, NO) containsString:@"unavailable"]);

        NSMutableDictionary *bad = [item mutableCopy];
        for (id value in @[@YES, @0, @(-1), @1.5, @1000001, @"2", NSNull.null]) {
            bad[@"page"] = value;
            assert([follow(reader, bad, NO) containsString:@"invalid"]);
        }
        bad[@"page"] = @2;
        bad[@"label"] = renamed;
        assert([follow(reader, bad, NO) containsString:@"invalid"]);
        bad[@"label"] = @"Refiled.pdf";
        bad[@"sha256"] = @"invalid";
        assert([follow(reader, bad, NO) containsString:@"invalid"]);
        bad[@"sha256"] = bookmarkDigest(other);
        bad[@"page"] = @3;
        assert([follow(reader, bad, NO) containsString:@"unavailable"]);
        bad[@"path"] = renamed;
        assert([follow(reader, bad, NO) containsString:@"invalid"]);
        assert(!bookmarkSnapshot(first, [root.path stringByAppendingString:@"/other/"]));
        NSString *link = [root.path stringByAppendingPathComponent:@"Linked.pdf"];
        assert(symlink(renamed.fileSystemRepresentation, link.fileSystemRepresentation) == 0);
        assert(!bookmarkSnapshot(link, nil));
        NSString *huge = [root.path stringByAppendingPathComponent:@"Large.pdf"];
        int fd = open(huge.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0600);
        assert(fd >= 0 && !ftruncate(fd, 128*1024*1024 + 1));
        close(fd);
        assert(!bookmarkSnapshot(huge, nil));
    }
}
'''


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "Mac build tools required")
class PDFBookmarks(unittest.TestCase):
    def test_exact_page_identity_and_navigation(self):
        with tempfile.TemporaryDirectory() as folder:
            harness = Path(folder) / "reader-check.m"
            binary = Path(folder) / "reader-check"
            harness.write_text(HARNESS, encoding="utf-8")
            subprocess.run(["xcrun", "clang", "-fobjc-arc", "-I", APP, "-framework", "Cocoa",
                            "-framework", "PDFKit", "-framework", "Quartz", "-framework", "CoreGraphics",
                            harness, "-o", binary], check=True)
            env = dict(os.environ, HOME=folder, CFFIXED_USER_HOME=folder)
            subprocess.run([binary, folder], cwd=folder, env=env, check=True, timeout=45)
