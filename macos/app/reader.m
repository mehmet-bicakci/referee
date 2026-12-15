#import "reader.h"
#import "evidence.h"
#import <PDFKit/PDFKit.h>
#import <Quartz/Quartz.h>
#import <Vision/Vision.h>
#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static const NSUInteger pinByteLimit=128*1024*1024;
static NSData *pinBytes(NSString *path) {
    if (![path.pathExtension.lowercaseString isEqual:@"pdf"]) return nil;
    struct stat s;
    if (lstat(path.fileSystemRepresentation,&s)!=0 || !S_ISREG(s.st_mode) ||
        (s.st_flags & 0x40000000) || s.st_size<1 || s.st_size>pinByteLimit) return nil;
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);
    if (fd<0) return nil;
    if (fstat(fd,&s)!=0 || !S_ISREG(s.st_mode) || (s.st_flags & 0x40000000) ||
        s.st_size<1 || s.st_size>pinByteLimit) {close(fd);return nil;}
    NSFileHandle *handle=[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    NSData *bytes=[handle readDataUpToLength:(NSUInteger)s.st_size error:nil];
    BOOL stable=bytes.length==(NSUInteger)s.st_size;
    struct stat now;
    stable=stable && fstat(fd,&now)==0 && now.st_size==s.st_size &&
        now.st_mtimespec.tv_sec==s.st_mtimespec.tv_sec && now.st_mtimespec.tv_nsec==s.st_mtimespec.tv_nsec;
    [handle closeFile];
    return stable ? bytes : nil;
}

// Detect edits and replacements while other files in the batch are read.
// Ignore access time, which may change because of our own verification.
static NSData *sourceStamp(NSString *path) {
    struct stat s;
    if (![path.pathExtension.lowercaseString isEqual:@"pdf"] ||
        lstat(path.fileSystemRepresentation,&s)!=0 || !S_ISREG(s.st_mode)) return nil;
    uint64_t stamp[]={s.st_dev,s.st_ino,s.st_size,s.st_mtimespec.tv_sec,s.st_mtimespec.tv_nsec,
                      s.st_ctimespec.tv_sec,s.st_ctimespec.tv_nsec};
    return [NSData dataWithBytes:stamp length:sizeof(stamp)];
}

static NSString *pinDigest(NSData *bytes) {
    if (!bytes.length || bytes.length>pinByteLimit) return nil;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,hash);
    char text[2*CC_SHA256_DIGEST_LENGTH+1];
    static const char digits[]="0123456789abcdef";
    for (NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;i++) {
        text[2*i]=digits[hash[i]>>4]; text[2*i+1]=digits[hash[i]&15];
    }
    text[sizeof(text)-1]=0;
    return @(text);
}

static BOOL validPin(NSDictionary *pin) {
    if (![pin isKindOfClass:NSDictionary.class] || pin.count!=3) return NO;
    id hash=pin[@"sha256"], label=pin[@"label"], page=pin[@"page"];
    if (![hash isKindOfClass:NSString.class] || [hash length]!=64 ||
        [hash rangeOfString:@"^[0-9a-f]{64}$" options:NSRegularExpressionSearch].location!=0 ||
        ![label isKindOfClass:NSString.class] || ![label length] || [label length]>255 ||
        [label rangeOfString:@"/"].location!=NSNotFound || ![page isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)page)==CFBooleanGetTypeID()) return NO;
    long long n=[page longLongValue];
    return n>=1 && n<=100000 && [page doubleValue]==(double)n;
}

// Candidate passages stay in the local reader, outside the writing-provider path.
static NSString *localSearchRole(NSString *label, NSString *registered) {
    if ([@[@"author response", @"response", @"report", @"correspondence"] containsObject:registered]) return nil;
    if ([@[@"manuscript", @"supplement"] containsObject:registered]) return registered;
    NSString *stem=label.stringByDeletingPathExtension.lowercaseString;
    NSString *name=[stem stringByReplacingOccurrencesOfString:@"[_.-]+" withString:@" "
        options:NSRegularExpressionSearch range:NSMakeRange(0,stem.length)];
    if ([name rangeOfString:@"\\b(?:author response|response to (?:the )?(?:reviewers?|referees?|editor)|^response|rebuttal|point by point|editor(?:ial)? (?:letter|decision)|cover letter|invitation|confirmation|certificate|receipt|(?:review(?:er)?|referee) (?:report|comments?)|^report|correspondence)\\b"
        options:NSRegularExpressionSearch].location!=NSNotFound) return nil;
    if ([name rangeOfString:@"\\b(?:supp(?:lement(?:ary|al)?)?\\d*|appendix|appendices|supporting (?:information|materials?))\\b"
        options:NSRegularExpressionSearch].location!=NSNotFound) return @"supplement";
    if ([name rangeOfString:@"\\b(?:manuscript|main text)\\b" options:NSRegularExpressionSearch].location!=NSNotFound) return @"manuscript";
    return @"pdf";
}

static NSDictionary *linkedSearch(NSArray *plans, NSDictionary *excludedHashes, NSData *displayedBytes,
                                    NSString *question, NSString *hint, NSString *phrase) {
    NSMutableArray *coverage=[NSMutableArray array], *exclusions=[NSMutableArray array], *groups=[NSMutableArray array];
    NSMutableSet *seen=[NSMutableSet set];
    NSUInteger readable=0, attempts=0;
    // Read, hash and extract one file at a time. Never return paths, raw bytes or
    // a full page inventory of text to WebKit. Each link must be accounted for.
    for (NSDictionary *source in plans) @autoreleasepool {
        NSString *label=source[@"label"], *reason=source[@"reason"];
        BOOL shown=[source[@"displayed"] boolValue];
        if (!reason && coverage.count>=8) reason=@"eight distinct PDFs already searched · open this file and search again";
        if (!reason && attempts>=24) reason=@"file check limit reached · open this file and search again";
        NSData *bytes=nil;
        NSString *digest=nil;
        if (!reason) {
            attempts++;
            bytes=pinBytes(source[@"path"]);
            digest=pinDigest(bytes);
            if (!digest) reason=@"unavailable locally, changed while reading or larger than 128 MB";
            else if (source[@"hash"] && ![source[@"hash"] isEqual:digest]) reason=@"kept version could not be verified";
            else if (shown && ![bytes isEqualToData:displayedBytes]) reason=@"file changed since opening · reopen it before checking";
            else if (excludedHashes[digest]) reason=excludedHashes[digest];
            else if ([seen containsObject:digest]) reason=@"identical PDF already checked";
            else if (!validPin(@{@"sha256":digest,@"label":label,@"page":@1})) reason=@"cannot make a verified page link";
        }
        if (reason) {
            [exclusions addObject:@{@"label":label,@"reason":reason}];
            continue;
        }
        [seen addObject:digest];
        NSDictionary *scan=ReviewQuestionEvidence(bytes,question,hint,phrase);
        NSMutableDictionary *info=[scan mutableCopy];
        [info removeObjectForKey:@"leads"];
        info[@"sha256"]=digest;
        info[@"label"]=label;
        info[@"role"]=source[@"role"];
        info[@"displayed"]=source[@"displayed"];
        info[@"selectedPages"]=[scan[@"leads"] valueForKey:@"page"];
        readable+=[info[@"readable"] unsignedIntegerValue];
        [coverage addObject:info];
        NSMutableArray *group=[NSMutableArray array];
        for (NSDictionary *hit in scan[@"leads"]) {
            NSDictionary *pin=@{@"sha256":digest,@"label":label,@"page":hit[@"page"]};
            if (validPin(pin)) [group addObject:@{@"pin":pin,@"text":hit[@"text"],
                @"role":info[@"role"],@"displayed":info[@"displayed"]}];
        }
        [groups addObject:group];
    }
    // Surface the best match from each source first, even if a manuscript has
    // many high-scoring passages and its supplement has only one.
    NSMutableArray *leads=[NSMutableArray array];
    for (NSUInteger rank=0;rank<5;rank++)
        for (NSArray *group in groups) if (rank<group.count) [leads addObject:group[rank]];
    return @{@"scope":@"linked",@"readable":@(readable),@"coverage":coverage,
        @"exclusions":exclusions,@"leads":leads};
}

#include "reader-tools.inc"

@interface ReviewReader () <PDFDocumentDelegate, PDFViewDelegate>
@property NSMutableOrderedSet<NSString *> *files;
@property NSUInteger indexedCount;
@property NSMutableDictionary<NSString *, NSNumber *> *pages;
@property NSString *selectedPath;
@property NSPopUpButton *picker;
@property NSButton *unlinkButton, *revealButton, *previousPageButton, *nextPageButton;
@property NSButton *previousHitButton, *nextHitButton;
@property NSSearchField *search;
@property NSTextField *page, *total, *message, *hits;
@property NSStackView *navigation, *searchBar;
@property NSView *canvas;
@property PDFView *pdf;
@property QLPreviewView *preview;
@property NSMutableArray<PDFSelection *> *matches;
@property NSUInteger matchIndex;
@property NSString *query;
@property NSString *pending;
@property NSData *displayedBytes;
@property NSString *displayedDigest;
@property NSUInteger pinGeneration;
@property ReviewKeptPDFs *kept;
@property NSDictionary<NSString *,NSDictionary *> *keptByPath;
@property NSButton *keepButton;
@property NSTextView *localText;
@property NSString *currentManuscript;
@property NSOperationQueue *linkedSearchQueue;
@property BOOL verifyingPins;
@property ReviewRegionView *regions;
@property NSStackView *tools, *scanBar;
@property NSButton *areaButton, *ocrButton, *ocrPin, *ocrPrevious, *ocrNext;
@property NSSearchField *ocrQuery;
@property NSTextField *ocrCount, *ocrLine;
@property NSArray *ocrLines, *ocrMatches;
@property NSUInteger ocrIndex;
@property PDFPage *ocrPage;
@property VNRecognizeTextRequest *ocrRequest;
@end

@implementation ReviewReader

- (instancetype)initWithRoot:(NSURL *)root sources:(NSArray *)sources {
    self = [super initWithFrame:NSMakeRect(0, 0, 500, 700)];
    if (!self) return nil;
    _files = [NSMutableOrderedSet orderedSet];
    _pages = [NSMutableDictionary dictionary];
    _matches = [NSMutableArray array];
    NSString *base = root.path.stringByResolvingSymlinksInPath;
    for (NSDictionary *source in sources) {
        if (![source isKindOfClass:NSDictionary.class]) continue;
        NSString *relative = source[@"path"];
        if (![relative isKindOfClass:NSString.class] || !relative.length || relative.isAbsolutePath ||
            [relative.pathComponents containsObject:@".."]) continue;
        NSString *path = [base stringByAppendingPathComponent:relative];
        if ([path.stringByResolvingSymlinksInPath hasPrefix:[base stringByAppendingString:@"/"]]) [_files addObject:path];
    }
    _indexedCount = _files.count;
    [self buildControls];
    [self restorePaths:@[]];
    return self;
}

- (NSButton *)button:(NSString *)symbol label:(NSString *)label action:(SEL)action {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
    NSButton *button = [NSButton buttonWithImage:image target:self action:action];
    button.bezelStyle = NSBezelStyleRegularSquare;
    button.bordered = NO;
    button.toolTip = label;
    button.accessibilityLabel = label;
    [button.widthAnchor constraintEqualToConstant:26].active = YES;
    [button.heightAnchor constraintEqualToConstant:26].active = YES;
    return button;
}

- (void)fillCanvas:(NSView *)view {
    view.frame = self.canvas.bounds;
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.canvas addSubview:view];
}

- (NSButton *)actionButton:(NSString *)title tip:(NSString *)tip action:(SEL)action {
    NSButton *button=[NSButton buttonWithTitle:title target:self action:action];
    button.controlSize=NSControlSizeSmall;
    button.bezelStyle=NSBezelStyleRounded;
    button.toolTip=tip;
    return button;
}

- (void)buildEvidenceControls {
    self.regions=[[ReviewRegionView alloc] initWithFrame:self.canvas.bounds];
    self.regions.pdf=self.pdf;
    [self fillCanvas:self.regions];
    [NSNotificationCenter.defaultCenter addObserver:self.regions selector:@selector(redraw:)
        name:PDFViewScaleChangedNotification object:self.pdf];
    __weak ReviewReader *weak=self;
    self.regions.onPick=^(PDFPage *page, NSArray *rect) {
        ReviewReader *reader=weak;
        [reader setPicking:NO];
        if (page && rect) [reader capturePage:page rects:@[rect] kind:@"area"];
        else if (page && reader.onNotice) reader.onNotice(@"drag a larger area on a single page.");
    };
    NSButton *selection=[self actionButton:@"pin selection" tip:@"select text on one page, then pin its location without the words" action:@selector(captureSelection:)];
    self.areaButton=[self actionButton:@"pin area" tip:@"drag over a figure, table or scanned passage · esc cancels" action:@selector(togglePicking:)];
    self.ocrButton=[self actionButton:@"scan page" tip:@"recognize text on this page with Apple Vision on this mac · temporary, never sent to an assistant" action:@selector(readScan:)];
    NSButton *clear=[self button:@"eraser" label:@"hide the highlight without removing a pin" action:@selector(clearHighlight:)];
    self.tools=[NSStackView stackViewWithViews:@[selection,self.areaButton,self.ocrButton,[NSView new],clear]];
    self.tools.spacing=5;

    self.ocrQuery=[NSSearchField new];
    self.ocrQuery.maximumRecents=0;
    self.ocrQuery.placeholderString=@"filter scanned lines";
    self.ocrQuery.sendsSearchStringImmediately=YES;
    self.ocrQuery.target=self;
    self.ocrQuery.action=@selector(filterScan:);
    [self.ocrQuery setContentHuggingPriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self.ocrQuery setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.ocrCount=[NSTextField labelWithString:@""];
    self.ocrCount.font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    self.ocrPrevious=[self button:@"chevron.up" label:@"previous recognized line" action:@selector(moveScan:)];
    self.ocrNext=[self button:@"chevron.down" label:@"next recognized line" action:@selector(moveScan:)];
    self.ocrPin=[self actionButton:@"pin line" tip:@"pin this area only, without recognized text" action:@selector(pinScan:)];
    NSButton *close=[self button:@"xmark" label:@"discard this temporary scan" action:@selector(closeScan:)];
    self.scanBar=[NSStackView stackViewWithViews:@[self.ocrQuery,self.ocrCount,self.ocrPrevious,self.ocrNext,self.ocrPin,close]];
    self.scanBar.spacing=4;
    self.ocrLine=[NSTextField wrappingLabelWithString:@""];
    self.ocrLine.selectable=YES;
    self.ocrLine.maximumNumberOfLines=3;
    self.ocrLine.lineBreakMode=NSLineBreakByTruncatingTail;
    self.ocrLine.font=[NSFont systemFontOfSize:12];
    self.ocrLine.accessibilityLabel=@"unverified text recognized on this mac";
    [self.ocrLine setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.ocrLine.hidden=self.scanBar.hidden=YES;
}

- (void)setPicking:(BOOL)picking {
    self.regions.picking=picking;
    self.areaButton.title=picking ? @"cancel area" : @"pin area";
}

- (void)togglePicking:(id)sender {
    [self setPicking:!self.regions.picking];
    if (self.regions.picking && self.onNotice) self.onNotice(@"drag over a figure or passage on one page. press esc to cancel.");
}

- (void)clearHighlight:(id)sender {
    [self setPicking:NO];
    [self.regions highlight:nil page:nil];
    if (sender) [self.pdf clearSelection];
}

- (void)capturePage:(PDFPage *)page rects:(NSArray *)rects kind:(NSString *)kind {
    NSDictionary *pin=[self pinForPage:page];
    NSDictionary *capture=@{@"pin":pin ?: @{},@"kind":kind,@"rects":[rects copy]};
    if (!self.onCapture || !validReaderCapture(capture)) {
        if (self.onNotice) self.onNotice(@"could not pin this location. use a verified local pdf and select a shorter passage.");
        return;
    }
    [self.pdf clearSelection];
    [self.regions highlight:rects page:page];
    self.onCapture(capture);
}

- (void)captureSelection:(id)sender {
    [self setPicking:NO];
    PDFSelection *selection=self.pdf.currentSelection;
    if (selection.pages.count!=1) {
        if (self.onNotice) self.onNotice(@"select text on one page first. for a scanned page, use pin area.");
        return;
    }
    PDFPage *page=selection.pages.firstObject;
    NSMutableArray *rects=[NSMutableArray array];
    for (PDFSelection *line in selection.selectionsByLine) {
        NSArray *rect=normalizedRegion([line boundsForPage:page],[page boundsForBox:kPDFDisplayBoxCropBox]);
        if (rect) [rects addObject:rect];
        if (rects.count>128) break;
    }
    [self capturePage:page rects:rects kind:@"text"];
}

- (void)revealRects:(NSArray *)rects page:(PDFPage *)page {
    if (!page || page.document!=self.pdf.document || !rects.count) return;
    [self setPicking:NO];
    [self.regions highlight:rects page:page];
    CGRect box=pageRegion(rects.firstObject,[page boundsForBox:kPDFDisplayBoxCropBox]);
    [self.pdf goToRect:CGRectInset(box,-8,-8) onPage:page];
}

- (void)closeScan:(id)sender {
    VNRecognizeTextRequest *pending=self.ocrRequest;
    self.ocrRequest=nil;
    if(pending) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{[pending cancel];});
    self.ocrLines=self.ocrMatches=nil;
    self.ocrPage=nil;
    self.ocrQuery.stringValue=self.ocrCount.stringValue=self.ocrLine.stringValue=@"";
    self.ocrButton.enabled=YES;
    self.ocrLine.hidden=self.scanBar.hidden=YES;
    if (sender) [self clearHighlight:nil];
}

- (void)showScanLine {
    NSUInteger count=self.ocrMatches.count;
    self.ocrPrevious.enabled=self.ocrNext.enabled=count>1;
    self.ocrPin.enabled=count>0;
    self.ocrCount.stringValue=[NSString stringWithFormat:@"p. %lu · %lu/%lu",
        (unsigned long)[self.pdf.document indexForPage:self.ocrPage]+1,(unsigned long)(count ? self.ocrIndex+1 : 0),(unsigned long)count];
    if (!count) {
        self.ocrLine.stringValue=@"no scanned lines match. try a shorter phrase.";
        [self clearHighlight:nil];
        return;
    }
    NSDictionary *line=self.ocrMatches[self.ocrIndex];
    self.ocrLine.stringValue=line[@"text"];
    [self revealRects:@[line[@"region"]] page:self.ocrPage];
}

- (void)filterScan:(id)sender {
    if (!self.ocrPage || !self.ocrLines.count) return;
    NSString *term=[self.ocrQuery.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray *matches=[NSMutableArray array];
    for (NSDictionary *line in self.ocrLines)
        if (!term.length || [line[@"text"] localizedStandardContainsString:term]) [matches addObject:line];
    self.ocrIndex=0;
    self.ocrMatches=matches;
    [self showScanLine];
}

- (void)moveScan:(NSButton *)sender {
    NSUInteger count=self.ocrMatches.count;
    if (!count) return;
    self.ocrIndex=(self.ocrIndex+(sender==self.ocrNext ? 1 : count-1))%count;
    [self showScanLine];
}

- (void)pinScan:(id)sender {
    if (!self.ocrMatches.count) return;
    [self capturePage:self.ocrPage rects:@[self.ocrMatches[self.ocrIndex][@"region"]] kind:@"area"];
}

- (void)expireScan:(VNRecognizeTextRequest *)request {
    if(!request || self.ocrRequest!=request)return;
    [self closeScan:nil];
    if(self.onNotice)self.onNotice(@"the scan timed out on this mac. use pin area to mark a passage or retry on a single page.");
}

- (void)readScan:(id)sender {
    NSDictionary *pin=self.pinCurrentPage;
    if (!pin || !self.pdf.document.allowsCopying) {
        if (self.onNotice) self.onNotice(@"scanning needs a verified local pdf that allows text extraction.");
        return;
    }
    [self closeScan:nil];
    [self clearHighlight:nil];
    self.ocrPage=self.pdf.currentPage;
    self.ocrLine.hidden=self.scanBar.hidden=NO;
    self.ocrLine.stringValue=@"recognizing this page on your mac…";
    self.ocrQuery.enabled=self.ocrPin.enabled=self.ocrPrevious.enabled=self.ocrNext.enabled=self.ocrButton.enabled=NO;
    VNRecognizeTextRequest *request=[VNRecognizeTextRequest new];
    request.recognitionLevel=VNRequestTextRecognitionLevelAccurate;
    request.automaticallyDetectsLanguage=YES;
    self.ocrRequest=request;
    __weak ReviewReader *weak=self;
    __weak VNRecognizeTextRequest *token=request;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,25*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
        [weak expireScan:token];
    });
    NSData *bytes=self.displayedBytes;
    NSUInteger index=[pin[@"page"] unsignedIntegerValue]-1;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        @autoreleasepool {
            PDFDocument *document=[[PDFDocument alloc] initWithData:bytes];
            NSArray *lines=recognizePage([document pageAtIndex:index],request);
            dispatch_async(dispatch_get_main_queue(), ^{
                ReviewReader *reader=weak;
                if (reader.ocrRequest!=request || reader.displayedBytes!=bytes) return;
                reader.ocrRequest=nil;
                if (reader.pdf.currentPage!=reader.ocrPage) {
                    [reader closeScan:nil];
                    if (reader.onNotice) reader.onNotice(@"page changed. scan the page you want to inspect.");
                    return;
                }
                reader.ocrButton.enabled=YES;
                if (!lines.count) {
                    reader.ocrLine.stringValue=lines ? @"no text detected. use pin area to mark a passage." :
                        @"recognition unavailable. use pin area to mark a passage.";
                    return;
                }
                reader.ocrQuery.enabled=YES;
                reader.ocrLines=lines;
                [reader filterScan:nil];
                if (reader.onNotice) reader.onNotice(@"temporary scan on this mac. check recognized words and numbers against the page before relying on them.");
            });
        }
    });
}

- (void)buildControls {
    self.picker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.picker.target = self;
    self.picker.action = @selector(selectFile:);
    self.picker.accessibilityLabel = @"manuscript and supplements";
    self.picker.cell.lineBreakMode = NSLineBreakByTruncatingMiddle;
    NSButton *add = [self button:@"paperclip" label:@"link local manuscript or supplements" action:@selector(addFiles:)];
    self.unlinkButton = [self button:@"minus.circle" label:@"unlink this added file" action:@selector(unlink:)];
    self.revealButton = [self button:@"folder" label:@"show in finder" action:@selector(reveal:)];
    self.keepButton=[NSButton buttonWithTitle:@"keep a private copy…" target:self action:@selector(keepDisplayedPDF:)];
    self.keepButton.bezelStyle=NSBezelStyleRounded;
    self.keepButton.toolTip=@"keep the displayed pdf on this mac independently of its original file";
    [self.keepButton setContentHuggingPriority:249 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *files = [NSStackView stackViewWithViews:@[self.picker, add, self.unlinkButton, self.revealButton, self.keepButton]];

    self.search = [[NSSearchField alloc] init];
    self.search.placeholderString = @"find in pdf";
    self.search.sendsWholeSearchString = YES;
    self.search.target = self;
    self.search.action = @selector(searchEntered:);
    self.hits = [NSTextField labelWithString:@""];
    self.hits.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    self.hits.textColor = NSColor.secondaryLabelColor;
    self.previousHitButton = [self button:@"chevron.up" label:@"previous match" action:@selector(moveHit:)];
    self.nextHitButton = [self button:@"chevron.down" label:@"next match" action:@selector(moveHit:)];
    self.searchBar = [NSStackView stackViewWithViews:@[self.search, self.hits, self.previousHitButton, self.nextHitButton]];
    for (NSView *field in @[self.picker, self.search]) {
        [field setContentHuggingPriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [field setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    }

    self.page = [NSTextField textFieldWithString:@""];
    self.page.alignment = NSTextAlignmentCenter;
    self.page.accessibilityLabel = @"go to page";
    self.page.target = self;
    self.page.action = @selector(goToPage:);
    [self.page.widthAnchor constraintEqualToConstant:48].active = YES;
    self.total = [NSTextField labelWithString:@""];
    self.total.textColor = NSColor.secondaryLabelColor;
    self.previousPageButton = [self button:@"chevron.left" label:@"previous page" action:@selector(movePage:)];
    self.nextPageButton = [self button:@"chevron.right" label:@"next page" action:@selector(movePage:)];
    NSButton *out = [self button:@"minus.magnifyingglass" label:@"zoom out" action:@selector(zoom:)];
    out.tag = -1;
    NSButton *fit = [self button:@"arrow.left.and.right" label:@"fit width" action:@selector(zoom:)];
    NSButton *in = [self button:@"plus.magnifyingglass" label:@"zoom in" action:@selector(zoom:)];
    in.tag = 1;
    self.navigation = [NSStackView stackViewWithViews:@[self.previousPageButton, self.page, self.total,
        self.nextPageButton, [NSView new], out, fit, in]];

    self.canvas = [[NSView alloc] initWithFrame:self.bounds];
    self.pdf = [[PDFView alloc] initWithFrame:self.bounds];
    self.pdf.delegate = self;
    self.pdf.displayMode = kPDFDisplaySinglePageContinuous;
    self.pdf.displayDirection = kPDFDisplayDirectionVertical;
    [self fillCanvas:self.pdf];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(pageChanged:)
                                              name:PDFViewPageChangedNotification object:self.pdf];
    self.message = [NSTextField wrappingLabelWithString:@""];
    self.message.textColor = NSColor.secondaryLabelColor;
    self.message.alignment = NSTextAlignmentCenter;
    self.message.translatesAutoresizingMaskIntoConstraints = NO;
    [self.canvas addSubview:self.message];
    [NSLayoutConstraint activateConstraints:@[
        [self.message.centerXAnchor constraintEqualToAnchor:self.canvas.centerXAnchor],
        [self.message.centerYAnchor constraintEqualToAnchor:self.canvas.centerYAnchor],
        [self.message.widthAnchor constraintEqualToAnchor:self.canvas.widthAnchor multiplier:0.8]
    ]];

    [self buildEvidenceControls];
    NSStackView *layout = [NSStackView stackViewWithViews:@[files, self.searchBar, self.tools, self.canvas,
        self.scanBar, self.ocrLine, self.navigation]];
    layout.orientation = NSUserInterfaceLayoutOrientationVertical;
    layout.alignment = NSLayoutAttributeLeading;
    layout.spacing = 7;
    layout.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:layout];
    for (NSView *view in layout.arrangedSubviews) {
        [view.widthAnchor constraintEqualToAnchor:layout.widthAnchor].active = YES;
    }
    [NSLayoutConstraint activateConstraints:@[
        [layout.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
        [layout.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12],
        [layout.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
        [layout.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10]
    ]];
}

- (NSArray<NSString *> *)extraPaths {
    NSMutableArray *answer=[NSMutableArray array];
    for(NSUInteger i=self.indexedCount;i<self.files.count;i++) {
        NSString *p=self.files[i];
        if(!self.keptByPath[p])[answer addObject:p];
    }
    return answer;
}

- (void)configureKeptPDFs:(ReviewKeptPDFs *)library {
    self.kept=library;
}

- (void)refreshManagedFiles {
    NSString *prior=self.selectedPath;
    NSUInteger page=self.pdf.currentPage ? [self.pdf.document indexForPage:self.pdf.currentPage]+1 : 0;
    [self restorePaths:self.extraPaths selecting:prior];
    if(page && [prior isEqual:self.selectedPath]) [self showPage:page];
}
- (void)restorePaths:(NSArray *)paths {
    [self restorePaths:paths selecting:nil];
}

- (void)restorePaths:(NSArray *)paths selecting:(NSString *)preferred {
    [self.files removeObjectsInRange:NSMakeRange(self.indexedCount, self.files.count - self.indexedCount)];
    if ([paths isKindOfClass:NSArray.class]) {
        for (NSString *path in paths) {
            if ([path isKindOfClass:NSString.class] && [path hasPrefix:@"/"]) [self.files addObject:path.stringByStandardizingPath];
        }
    }
    NSMutableDictionary *cached=[NSMutableDictionary dictionary];
    NSArray *copies=[self.kept.copies sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b) {
        NSArray *order=@[@"manuscript",@"supplement",@"author response",@"report",@"correspondence",@"document"];
        NSString *ar=a[@"role"] ?: @"document";
        NSString *br=b[@"role"] ?: @"document";
        NSUInteger ai=[order indexOfObject:ar], bi=[order indexOfObject:br];
        if(ai!=bi)return ai<bi ? NSOrderedAscending : NSOrderedDescending;
        if(ai==0 && [a[@"version"] isKindOfClass:NSNumber.class] && [b[@"version"] isKindOfClass:NSNumber.class]) {
            NSComparisonResult byVersion=[b[@"version"] compare:a[@"version"]];
            if(byVersion!=NSOrderedSame)return byVersion;
        }
        if(ai==0 && [a[@"version"] isKindOfClass:NSNumber.class]!=[b[@"version"] isKindOfClass:NSNumber.class])
            return [a[@"version"] isKindOfClass:NSNumber.class] ? NSOrderedAscending : NSOrderedDescending;
        return [b[@"keptAt"] compare:a[@"keptAt"]];
    }];
    self.currentManuscript=nil;
    for(NSDictionary *item in copies) {
        NSString *path=item[@"path"];
        cached[path]=item;
        [self.files addObject:path];
        if(!self.currentManuscript && [item[@"role"] isEqual:@"manuscript"] &&
           [path.pathExtension isEqual:@"pdf"] && [NSFileManager.defaultManager isReadableFileAtPath:path])
            self.currentManuscript=path;
    }
    self.keptByPath=cached;
    NSString *first = self.files.firstObject;
    for (NSString *path in self.files) {
        if ([path.pathExtension.lowercaseString isEqual:@"pdf"] && [NSFileManager.defaultManager isReadableFileAtPath:path]) {
            first = path;
            break;
        }
    }
    [self reloadPicker:(preferred && [self.files containsObject:preferred]) ? preferred : (self.currentManuscript ?: first)];
}

- (NSString *)displayLabel:(NSString *)path {
    NSDictionary *kept=self.keptByPath[path];
    return kept ? kept[@"label"] : path.lastPathComponent;
}

- (void)reloadPicker:(NSString *)path {
    [self.picker removeAllItems];
    NSUInteger number = 0;
    NSMutableOrderedSet *menuFiles=[NSMutableOrderedSet orderedSet];
    if(self.currentManuscript)[menuFiles addObject:self.currentManuscript];
    for(NSString *p in self.files)if(self.keptByPath[p])[menuFiles addObject:p];
    [menuFiles addObjectsFromArray:self.files.array];
    for (NSString *item in menuFiles) {
        NSDictionary *kept=self.keptByPath[item];
        NSString *label=[self displayLabel:item];
        NSString *role=kept[@"role"];
        NSString *prefix=role ? ([role isEqual:@"manuscript"] ?
            ([item isEqual:self.currentManuscript] ? @"current manuscript" : @"earlier version") : role) : @"kept pdf";
        NSString *title = kept ? [NSString stringWithFormat:@"%@ · %@",prefix,label]
            : [NSString stringWithFormat:@"archive source · %lu  ·  %@", (unsigned long)++number,label];
        NSMenuItem *entry=[[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
        entry.representedObject=item;
        entry.toolTip=kept ? @"stored in referee" : @"older archive source";
        [self.picker.menu addItem:entry];
    }
    if (path) {
        for(NSMenuItem *entry in self.picker.itemArray)if([entry.representedObject isEqual:path]){
            [self.picker selectItem:entry];break;
        }
    }
    else [self.picker addItemWithTitle:@"no files linked"];
    self.picker.enabled = path != nil;
    [self selectFile:nil];
}

- (void)addFiles:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = YES;
    panel.canChooseDirectories = NO;
    panel.prompt = @"link files";
    panel.message = @"link files to this review in their current location";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK || !panel.URLs.count) return;
        NSUInteger before = self.files.count;
        for (NSURL *url in panel.URLs) [self.files addObject:url.path.stringByStandardizingPath];
        [self reloadPicker:panel.URLs.firstObject.path.stringByStandardizingPath];
        if (self.files.count != before && self.onChange) self.onChange();
    }];
}

- (void)keepDisplayedPDF:(id)sender {
    if(!self.kept || !self.displayedBytes || self.keptByPath[self.selectedPath ?: @""] ||
       (self.canKeep && !self.canKeep())) return;
    NSData *bytes=self.displayedBytes;
    NSString *name=[self displayLabel:self.selectedPath];
    NSDictionary *pagePin=[self pinCurrentPage];
    NSUInteger number=pagePin ? [pagePin[@"page"] unsignedIntegerValue] : 1;
    NSAlert *prompt=[NSAlert new];
    prompt.messageText=@"keep a private copy on this mac?";
    prompt.informativeText=@"only keep a copy if your review terms permit it. referee will leave the original in place and keep this exact version in local application storage, outside the review archive. referee does not encrypt this copy or include it in draft backups.";
    [prompt addButtonWithTitle:@"cancel"];
    [prompt addButtonWithTitle:@"keep private copy"];
    [prompt beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if(result!=NSAlertSecondButtonReturn || (self.canKeep && !self.canKeep())) return;
        self.keepButton.enabled=NO;
        if(self.onNotice)self.onNotice(@"saving and verifying the private pdf…");
        ReviewKeptPDFs *library=self.kept;
        NSUInteger generation=self.pinGeneration;
        __weak ReviewReader *weak=self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
            NSError *error=nil;
            NSDictionary *item=[library keep:bytes label:name error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                ReviewReader *reader=weak;
                if(!reader)return;
                BOOL unchanged=reader.pinGeneration==generation;
                if(!item) {
                    if(unchanged)reader.keepButton.enabled=YES;
                    if(reader.onNotice)reader.onNotice(error.localizedDescription ?: @"could not keep this pdf.");
                    return;
                }
                NSString *current=reader.selectedPath;
                NSUInteger visible=reader.pdf.currentPage ? [reader.pdf.document indexForPage:reader.pdf.currentPage]+1 : 0;
                [reader restorePaths:reader.extraPaths selecting:unchanged ? item[@"path"] : current];
                NSUInteger page=unchanged ? number : visible;
                if(page)[reader showPage:page];
                if(reader.onNotice)reader.onNotice(@"exact pdf kept on this mac. the original was not changed.");
            });
        });
    }];
}

- (void)unlink:(id)sender {
    if (!self.selectedPath || [self.files indexOfObject:self.selectedPath] < self.indexedCount) return;
    NSDictionary *kept=self.keptByPath[self.selectedPath];
    if(kept){
        NSAlert *prompt=[NSAlert new];
        prompt.messageText=@"remove this private copy?";
        prompt.informativeText=@"this removes only referee’s copy. an original or matching linked pdf is not affected. any pin needs an identical version to stay usable.";
        [prompt addButtonWithTitle:@"cancel"];
        [prompt addButtonWithTitle:@"remove private copy"];
        [prompt beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse reply){
            if(reply!=NSAlertSecondButtonReturn)return;
            NSError *error=nil;
            BOOL removed=[self.kept remove:kept[@"hash"] error:&error];
            if(removed)[self restorePaths:self.extraPaths];
            if(self.onNotice)self.onNotice(removed ? @"private copy removed. the original was not touched." : (error.localizedDescription ?: @"the private copy was not removed."));
        }];
        return;
    }
    [self.files removeObject:self.selectedPath];
    [self reloadPicker:self.files.firstObject];
    if (self.onChange) self.onChange();
}

- (void)reveal:(id)sender {
    if (self.selectedPath) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:self.selectedPath]]];
}

- (NSString *)currentPath {
    return self.pdf.document ? self.selectedPath : nil;
}

- (void)selectFile:(id)sender {
    [self loadSelection];
    if (self.onDocument) self.onDocument();
}

- (void)setExternalAllowed:(BOOL)allowed {
    if (_externalAllowed == allowed) return;
    _externalAllowed = allowed;
    if (self.selectedPath && ![self.selectedPath.pathExtension.lowercaseString isEqual:@"pdf"])
        [self loadSelection];
}

- (void)loadSelection {
    [self loadSelectionWithVerifiedBytes:nil digest:nil page:0];
}

- (void)loadSelectionWithVerifiedBytes:(NSData *)verified digest:(NSString *)digest page:(NSUInteger)targetPage {
    self.pinGeneration++;
    [self closeScan:nil];
    [self clearHighlight:nil];
    self.tools.hidden=YES;
    self.displayedBytes=nil;
    self.displayedDigest=nil;
    PDFDocument *old = self.pdf.document;
    if (old && self.pdf.currentPage) self.pages[self.selectedPath] = @([old indexForPage:self.pdf.currentPage]);
    old.delegate = nil;
    [old cancelFindString];
    self.pdf.document = nil;
    self.pdf.hidden = self.navigation.hidden = YES;
    self.localText.enclosingScrollView.hidden=YES;
    self.preview.previewItem = nil;
    self.preview.hidden = YES;
    self.query = self.pending = nil;
    [self resetMatches];
    self.selectedPath = [self.picker.selectedItem.representedObject isKindOfClass:NSString.class] ?
        self.picker.selectedItem.representedObject : nil;
    NSDictionary *kept=self.keptByPath[self.selectedPath ?: @""];
    self.picker.toolTip = kept ? @"kept on this mac" : self.selectedPath;
    self.revealButton.enabled = self.selectedPath != nil;
    self.unlinkButton.enabled = self.selectedPath && ![kept[@"intakeReceipts"] count] &&
        [self.files indexOfObject:self.selectedPath] >= self.indexedCount;
    self.unlinkButton.toolTip=self.unlinkButton.accessibilityLabel=kept ? @"remove this private copy" : @"unlink this added file";
    self.keepButton.enabled=NO;
    self.message.hidden = NO;
    self.searchBar.hidden = !self.search.stringValue.length;
    self.hits.stringValue = @"select a pdf";
    if (!self.selectedPath) {
        self.message.stringValue = @"link a manuscript or supplement with the paperclip above.";
        return;
    }
    NSURL *url = [NSURL fileURLWithPath:self.selectedPath];
    NSNumber *regular = nil;
    if (!verified && (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue ||
        ![NSFileManager.defaultManager isReadableFileAtPath:self.selectedPath])) {
        self.message.stringValue = @"file unavailable. check its location and download it in finder, then select it again.";
        return;
    }
    if (![url.pathExtension.lowercaseString isEqual:@"pdf"]) {
        NSString *ext=url.pathExtension.lowercaseString;
        if([@[@"txt",@"md",@"eml",@"csv",@"tsv",@"r",@"json"] containsObject:ext]){
            NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:self.selectedPath error:nil];
            unsigned long long size=[attrs[NSFileSize] unsignedLongLongValue];
            NSData *bytes=size && size<=2*1024*1024 ? [NSData dataWithContentsOfURL:url options:0 error:nil] : nil;
            if(kept && ![pinDigest(bytes) isEqual:kept[@"hash"]]) bytes=nil;
            NSString *text=bytes ? [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] : nil;
            if(text){
                if(!self.localText){
                    NSScrollView *scroll=[NSScrollView new];
                    scroll.hasVerticalScroller=YES;scroll.borderType=NSNoBorder;
                    self.localText=[[NSTextView alloc] initWithFrame:self.canvas.bounds];
                    self.localText.editable=NO;self.localText.automaticLinkDetectionEnabled=NO;
                    self.localText.font=[NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
                    self.localText.textContainerInset=NSMakeSize(14,15);
                    self.localText.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
                    scroll.documentView=self.localText;
                    [self fillCanvas:scroll];
                }
                self.localText.string=text;
                self.localText.enclosingScrollView.hidden=NO;self.message.hidden=YES;
                return;
            }
        }
        if (!self.externalAllowed) {
            self.message.stringValue = @"system previews can open external content. allow previews in settings for this session, or select a local pdf.";
            return;
        }
        if (!self.preview) {
            self.preview = [[QLPreviewView alloc] initWithFrame:self.canvas.bounds style:QLPreviewViewStyleNormal];
            self.preview.autostarts = NO;
            [self fillCanvas:self.preview];
        }
        self.message.hidden = YES;
        self.preview.hidden = NO;
        self.preview.previewItem = url;
        return;
    }
    NSData *snapshot=verified ?: pinBytes(self.selectedPath);
    if(kept && ![(digest ?: pinDigest(snapshot)) isEqual:kept[@"hash"]]) {
        self.message.stringValue=@"the kept pdf could not be verified. link the original version before relying on it.";
        return;
    }
    PDFDocument *document = snapshot ? [[PDFDocument alloc] initWithData:snapshot] : [[PDFDocument alloc] initWithURL:url];
    if (document.isLocked || !document.pageCount) {
        self.message.stringValue = document.isLocked ? @"this pdf is locked. link an unlocked local copy to read it." :
            @"this pdf could not be read. check the file in finder.";
        return;
    }
    self.message.hidden = YES;
    self.pdf.hidden = self.navigation.hidden = self.searchBar.hidden = NO;
    self.pdf.document = document;
    self.displayedBytes = snapshot;
    self.tools.hidden=!snapshot;
    self.displayedDigest = digest ?: kept[@"hash"];
    self.keepButton.enabled=self.kept && snapshot && !kept;
    self.pdf.autoScales = YES;
    document.delegate = self;
    NSUInteger page = targetPage ? targetPage-1 : [self.pages[self.selectedPath] unsignedIntegerValue];
    if (page < document.pageCount && (page || targetPage)) [self.pdf goToPage:[document pageAtIndex:page]];
    [self pageChanged:nil];
    if (targetPage) {
        self.search.stringValue=@"";
        self.hits.stringValue=@"pinned page";
    } else [self findTerm:self.search.stringValue];
}

- (NSDictionary *)pinCurrentPage {
    return [self pinForPage:self.pdf.currentPage];
}

- (NSDictionary *)pinForPage:(PDFPage *)page {
    if (!page || page.document!=self.pdf.document || !self.displayedBytes) return nil;
    NSUInteger number=[self.pdf.document indexForPage:page]+1;
    if (![self.pdf.document pageCount] || number<1 || number>self.pdf.document.pageCount) return nil;
    if (!self.displayedDigest) self.displayedDigest=pinDigest(self.displayedBytes);
    NSString *label=[self displayLabel:self.selectedPath];
    NSDictionary *pin=@{@"sha256":self.displayedDigest ?: @"",@"page":@(number),@"label":label ?: @""};
    return validPin(pin) ? pin : nil;
}

- (void)currentPageText:(void (^)(NSDictionary *result))completion {
    NSDictionary *pin=self.pinCurrentPage;
    if (!pin) {
        completion(@{@"error":@"open a verified local pdf first."});
        return;
    }
    NSData *shown=self.displayedBytes;
    NSString *path=self.selectedPath;
    NSUInteger index=[pin[@"page"] unsignedIntegerValue]-1;
    __weak ReviewReader *weak=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        @autoreleasepool {
            NSData *stamp=sourceStamp(path);
            NSString *error=nil, *text=nil;
            BOOL truncated=NO;
            if (![pinBytes(path) isEqualToData:shown]) error=@"the pdf changed or is unavailable. reopen the original page.";
            else {
                PDFDocument *document=[[PDFDocument alloc] initWithData:shown];
                if (document.isLocked || !document.allowsCopying || index>=document.pageCount)
                    error=@"this page is unavailable or text extraction is restricted.";
                else {
                    text=[[[document pageAtIndex:index] string] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                    if (!text.length) error=@"no selectable text found. use scan page to inspect it locally.";
                    else if (text.length>32000) {
                        NSUInteger end=[text rangeOfComposedCharacterSequenceAtIndex:32000].location;
                        text=[text substringToIndex:end];
                        truncated=YES;
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                ReviewReader *reader=weak;
                if (reader.displayedBytes!=shown || ![reader.pinCurrentPage isEqual:pin] || ![stamp isEqual:sourceStamp(path)]) {
                    completion(@{@"error":@"the pdf or page changed while reading. try again."});
                } else if (error) completion(@{@"error":error});
                else completion(@{@"pin":pin,@"text":text,@"truncated":@(truncated)});
            });
        }
    });
}

- (void)linkedEvidenceForQuestion:(NSString *)question hint:(NSString *)hint phrase:(NSString *)phrase completion:(void (^)(NSDictionary *result))completion {
    NSArray *paths=[self.files.array copy];
    if (!paths.count) {completion(@{@"error":@"link a manuscript or supplement with the paperclip first."});return;}
    if (!self.linkedSearchQueue) {
        self.linkedSearchQueue=NSOperationQueue.new;
        self.linkedSearchQueue.qualityOfService=NSQualityOfServiceUtility;
        self.linkedSearchQueue.maxConcurrentOperationCount=1;
    }
    if (self.linkedSearchQueue.operationCount>=3) {
        completion(@{@"error":@"three linked searches are pending. wait for one to finish, then try again."});
        return;
    }
    NSData *shown=self.displayedBytes;
    NSDictionary *kept=self.keptByPath;
    NSMutableArray *plans=[NSMutableArray array];
    NSMutableDictionary *excludedHashes=[NSMutableDictionary dictionary];
    for (NSString *path in paths) {
        NSDictionary *item=kept[path];
        NSString *label=[self displayLabel:path];
        NSString *role=localSearchRole(label,item[@"role"]);
        BOOL current=[path isEqual:self.currentManuscript], displayed=shown && [path isEqual:self.selectedPath];
        NSString *reason=nil;
        if (![path.pathExtension.lowercaseString isEqual:@"pdf"]) reason=@"not a PDF · open separately";
        else if (!role) reason=@"appears to be a report or correspondence · check separately";
        else if (self.currentManuscript && [item[@"role"] isEqual:@"manuscript"] && !current)
            reason=@"earlier registered manuscript · search that PDF separately";
        NSUInteger priority=displayed ? 0 : current ? 1 : [role isEqual:@"manuscript"] ? 2 : [role isEqual:@"supplement"] ? 3 : 4;
        NSMutableDictionary *source=[@{@"path":path,@"label":label,@"role":role ?: @"pdf",
            @"displayed":@(displayed),@"priority":@(priority)} mutableCopy];
        if (item[@"hash"]) source[@"hash"]=item[@"hash"];
        if (reason) {
            source[@"reason"]=reason;
            if (item[@"hash"]) excludedHashes[item[@"hash"]]=reason;
        }
        [plans addObject:source];
    }
    [plans sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"priority"] compare:b[@"priority"]];
    }];
    __weak ReviewReader *weak=self;
    [self.linkedSearchQueue addOperationWithBlock:^{
        if (!weak) return;
        NSDictionary *result=linkedSearch(plans,excludedHashes,shown,question,hint,phrase);
        dispatch_async(dispatch_get_main_queue(), ^{
            ReviewReader *reader=weak;
            if (!reader) return;
            if (![reader.files.array isEqual:paths] || ![reader.keptByPath isEqual:kept]) {
                completion(@{@"error":@"the linked files changed during the search. search again."});
                return;
            }
            completion(result);
        });
    }];
}

- (void)evidenceForQuestion:(NSString *)question hint:(NSString *)hint phrase:(NSString *)phrase completion:(void (^)(NSDictionary *result))completion {
    NSData *pdf=self.displayedBytes;
    NSDictionary *origin=[self pinCurrentPage];
    if(!pdf || !origin){completion(@{@"error":@"open a readable local pdf of up to 128 mb to search for evidence."});return;}
    __weak ReviewReader *weak=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSDictionary *candidate=ReviewQuestionEvidence(pdf,question,hint,phrase);
        dispatch_async(dispatch_get_main_queue(), ^{
            ReviewReader *reader=weak;
            if(!reader)return;
            if(reader.displayedBytes!=pdf){completion(@{@"error":@"the pdf changed during the search. find evidence again."});return;}
            NSMutableArray *leads=[NSMutableArray array];
            for(NSDictionary *hit in candidate[@"leads"]){
                NSMutableDictionary *anchor=[origin mutableCopy];
                anchor[@"page"]=hit[@"page"];
                if(validPin(anchor))
                    [leads addObject:@{@"text":hit[@"text"],@"pin":anchor}];
            }
            NSMutableDictionary *result=[candidate mutableCopy];
            result[@"leads"]=leads;result[@"documentPin"]=origin;
            completion(result);
        });
    });
}

// Recheck the file behind each pin without using displayedBytes or changing
// selection. A relinked PDF may have a different name but must match exactly.
- (void)verifySourcePins:(NSArray *)pins completion:(void (^)(NSDictionary *result))completion {
    if (self.verifyingPins) {
        completion(@{@"available":@[],@"error":@"a file check is already running."});
        return;
    }
    NSMutableDictionary<NSString *, NSMutableOrderedSet *> *byDigest=[NSMutableDictionary dictionary];
    NSMutableOrderedSet *requested=[NSMutableOrderedSet orderedSet];
    NSMutableSet *labels=[NSMutableSet set];
    BOOL valid=[pins isKindOfClass:NSArray.class] && pins.count<=4096;
    if (valid) for (NSDictionary *pin in pins) {
        if (!validPin(pin)) {valid=NO; break;}
        NSString *digest=pin[@"sha256"];
        if (!byDigest[digest]) byDigest[digest]=[NSMutableOrderedSet orderedSet];
        NSDictionary *entry=[pin copy];
        [byDigest[digest] addObject:entry];
        [requested addObject:entry];
        [labels addObject:entry[@"label"]];
    }
    if (!valid) {
        completion(@{@"available":@[],@"error":@"invalid page links or more than 4096 links in one check."});
        return;
    }
    if (!requested.count) {completion(@{@"available":@[]}); return;}
    self.verifyingPins=YES;
    NSArray *paths=[self.files.array copy];
    NSDictionary *kept=self.keptByPath;
    __weak ReviewReader *weak=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSMutableOrderedSet *priority=[NSMutableOrderedSet orderedSet];
        for (NSString *path in paths) if (kept[path] && byDigest[kept[path][@"hash"]]) [priority addObject:path];
        for (NSString *path in paths) if ([labels containsObject:path.lastPathComponent]) [priority addObject:path];
        [priority addObjectsFromArray:paths];
        NSMutableSet *found=[NSMutableSet set];
        NSMutableDictionary *verified=[NSMutableDictionary dictionary];
        for (NSString *path in priority) @autoreleasepool {
            if (!byDigest.count || !weak) break;
            NSString *expected=kept[path][@"hash"];
            if (expected && !byDigest[expected]) continue;
            NSData *stamp=sourceStamp(path);
            NSData *bytes=stamp ? pinBytes(path) : nil;
            NSString *digest=pinDigest(bytes);
            if (!digest || (expected && ![digest isEqual:expected]) || !byDigest[digest]) continue;
            PDFDocument *doc=[[PDFDocument alloc] initWithData:bytes];
            if (doc && !doc.isLocked) {
                for (NSDictionary *pin in byDigest[digest]) {
                    NSUInteger page=[pin[@"page"] unsignedIntegerValue];
                    if (page<=doc.pageCount && [doc pageAtIndex:page-1]) [found addObject:pin];
                }
                verified[path]=stamp;
            }
            [byDigest removeObjectForKey:digest];
        }
        BOOL stable=YES;
        for (NSString *path in verified) if (![verified[path] isEqual:sourceStamp(path)]) {stable=NO; break;}
        NSMutableArray *available=[NSMutableArray array];
        for (NSDictionary *pin in requested) if ([found containsObject:pin]) [available addObject:pin];
        dispatch_async(dispatch_get_main_queue(), ^{
            ReviewReader *reader=weak;
            if (!reader) return;
            reader.verifyingPins=NO;
            if (!stable || ![reader.files.array isEqual:paths] || ![reader.keptByPath isEqual:kept]) {
                completion(@{@"available":@[],@"error":@"linked files changed during the check. check again."});
                return;
            }
            completion(@{@"available":available});
        });
    });
}

- (void)openCapture:(NSDictionary *)capture completion:(void (^)(NSString *message))completion {
    if (!validReaderCapture(capture)) { completion(@"this pinned location could not be verified.");return; }
    [self openPinnedPage:capture[@"pin"] rects:capture[@"rects"] completion:completion];
}

- (void)openPinnedPage:(NSDictionary *)pin completion:(void (^)(NSString *message))completion {
    [self openPinnedPage:pin rects:nil completion:completion];
}

- (void)openPinnedPage:(NSDictionary *)pin rects:(NSArray *)rects completion:(void (^)(NSString *message))completion {
    if (!validPin(pin)) {completion(@"this page pin could not be verified.");return;}
    NSUInteger generation=++self.pinGeneration;
    NSString *label=[pin[@"label"] copy], *want=[pin[@"sha256"] copy];
    NSUInteger number=[pin[@"page"] unsignedIntegerValue];
    NSMutableOrderedSet *ordered=[NSMutableOrderedSet orderedSet];
    if (self.selectedPath) [ordered addObject:self.selectedPath];
    for (NSString *p in self.files) if ([self.keptByPath[p][@"hash"] isEqual:want]) [ordered addObject:p];
    for (NSString *p in self.files) if ([[self displayLabel:p] isEqual:label]) [ordered addObject:p];
    [ordered addObjectsFromArray:self.files.array];
    NSArray *paths=ordered.array;
    NSDictionary *managed=self.keptByPath;
    __weak ReviewReader *weak=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSData *match=nil;
        NSString *path=nil;
        for (NSString *p in paths) @autoreleasepool {
            if(managed[p] && ![managed[p][@"hash"] isEqual:want])continue;
            NSData *bytes=pinBytes(p);
            if ([pinDigest(bytes) isEqual:want]) {match=bytes;path=p;break;}
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            ReviewReader *reader=weak;
            if (!reader || reader.pinGeneration!=generation) return;
            if (!match || ![reader.files containsObject:path]) {
                completion(@"the pinned pdf version is not available among linked files or private copies. link the original with the paperclip. no page was opened.");
                return;
            }
            PDFDocument *verified=[[PDFDocument alloc] initWithData:match];
            if (verified.isLocked || number>verified.pageCount) {
                completion(@"the pinned page could not be opened.");
                return;
            }
            for(NSMenuItem *entry in reader.picker.itemArray)if([entry.representedObject isEqual:path]){
                [reader.picker selectItem:entry];break;
            }
            [reader loadSelectionWithVerifiedBytes:match digest:want page:number];
            if (rects.count) {
                if (![reader.displayedDigest isEqual:want] || number>reader.pdf.document.pageCount) {
                    completion(@"the pinned region could not be opened.");
                    return;
                }
                [reader revealRects:rects page:[reader.pdf.document pageAtIndex:number-1]];
            }
            if (reader.onDocument) reader.onDocument();
            completion([NSString stringWithFormat:@"opened pinned page %lu.",(unsigned long)number]);
        });
    });
}

- (void)pageChanged:(NSNotification *)note {
    if (!self.pdf.document) return;
    if (self.onReadingPosition) {
        NSDictionary *pin=self.pinCurrentPage;
        if (pin) self.onReadingPosition(pin);
    }
    self.previousPageButton.enabled = self.pdf.canGoToPreviousPage;
    self.nextPageButton.enabled = self.pdf.canGoToNextPage;
    NSUInteger page = self.pdf.currentPage ? [self.pdf.document indexForPage:self.pdf.currentPage] : 0;
    self.page.integerValue = page + 1;
    self.total.stringValue = [NSString stringWithFormat:@"of %lu", (unsigned long)self.pdf.document.pageCount];
}

- (void)movePage:(NSButton *)sender {
    self.pinGeneration++;
    if (sender == self.nextPageButton) [self.pdf goToNextPage:sender];
    else [self.pdf goToPreviousPage:sender];
}

- (void)goToPage:(id)sender {
    self.pinGeneration++;
    [self showPage:self.page.integerValue];
}

- (void)showPage:(NSUInteger)number {
    if (number > 0 && number <= self.pdf.document.pageCount) {
        [self.pdf goToPage:[self.pdf.document pageAtIndex:number - 1]];
    } else NSBeep();
    [self pageChanged:nil];
}

- (void)zoom:(NSButton *)sender {
    if (!sender.tag) self.pdf.autoScales = YES;
    else if (sender.tag > 0) [self.pdf zoomIn:sender];
    else [self.pdf zoomOut:sender];
}

- (void)resetMatches {
    [self.pdf clearSelection];
    [self.matches removeAllObjects];
    self.matchIndex = 0;
    self.previousHitButton.enabled = self.nextHitButton.enabled = NO;
    self.hits.stringValue = @"";
}

- (void)searchEntered:(id)sender {
    if (self.matches.count && [self.query isEqual:self.search.stringValue]) [self moveHit:self.nextHitButton];
    else [self findTerm:self.search.stringValue];
}

- (void)findTerm:(NSString *)term {
    if (![term isKindOfClass:NSString.class]) return;
    term = [term stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    self.search.stringValue = term;
    self.searchBar.hidden = !term.length && !self.pdf.document;
    [self resetMatches];
    if (!self.pdf.document) {
        self.hits.stringValue = @"select a pdf";
        return;
    }
    if (self.pdf.document.isFinding) {
        self.pending = term;
        [self.pdf.document cancelFindString];
        return;
    }
    self.pending = nil;
    self.query = term;
    if (term.length) {
        self.hits.stringValue = @"searching…";
        [self.pdf.document beginFindString:term withOptions:NSCaseInsensitiveSearch];
    }
}

- (void)documentDidFindMatch:(NSNotification *)notification {
    if (notification.object != self.pdf.document || self.pending) return;
    PDFSelection *selection = notification.userInfo[PDFDocumentFoundSelectionKey];
    if (!selection) return;
    [self.matches addObject:selection];
    if (self.matches.count == 1) [self displayHit];
}

- (void)documentDidEndDocumentFind:(NSNotification *)notification {
    if (notification.object != self.pdf.document) return;
    if (self.pending) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.pending && notification.object == self.pdf.document) [self findTerm:self.pending];
        });
        return;
    }
    self.previousHitButton.enabled = self.nextHitButton.enabled = self.matches.count > 1;
    self.hits.stringValue = self.matches.count ?
        [NSString stringWithFormat:@"1 of %lu", (unsigned long)self.matches.count] : @"no text match";
}

- (void)moveHit:(NSButton *)sender {
    NSUInteger count = self.matches.count;
    if (!count) return;
    self.matchIndex = (self.matchIndex + (sender == self.nextHitButton ? 1 : count - 1)) % count;
    [self displayHit];
}

- (void)displayHit {
    [self clearHighlight:nil];
    PDFSelection *selection = self.matches[self.matchIndex];
    [self.pdf setCurrentSelection:selection animate:YES];
    [self.pdf scrollSelectionToVisible:nil];
    self.hits.stringValue = [NSString stringWithFormat:@"%lu of %lu", (unsigned long)self.matchIndex + 1,
                             (unsigned long)self.matches.count];
}

// Never follow a cross-document action to a local path or remote share.
- (void)PDFViewOpenPDF:(PDFView *)sender forRemoteGoToAction:(PDFActionRemoteGoTo *)action {
    NSAlert *blocked = [NSAlert new];
    blocked.messageText = @"linked document blocked";
    blocked.informativeText = @"add a trusted local supplement with the paperclip instead.";
    [blocked runModal];
}

// Keep external targets out of the preview until a reviewer explicitly chooses to visit them.
- (void)PDFViewWillClickOnLink:(PDFView *)sender withURL:(NSURL *)url {
    BOOL allowed = self.externalAllowed && [url.scheme.lowercaseString isEqual:@"https"] &&
        url.host.length && !url.user && !url.password;
    if (!allowed) {
        NSAlert *blocked = [NSAlert new];
        blocked.messageText = @"external link blocked";
        blocked.informativeText = @"only https links without embedded credentials are supported. enable external links in settings for this session to continue.";
        [blocked runModal];
        return;
    }
    NSAlert *prompt = [[NSAlert alloc] init];
    prompt.messageText = @"open this link in your browser?";
    prompt.informativeText = [@"a unique link, network address, visit time or signed-in account can identify you to the authors. check the destination before continuing.\n\n" stringByAppendingString:url.absoluteString];
    [prompt addButtonWithTitle:@"cancel"];
    [prompt addButtonWithTitle:@"open link"];
    if ([prompt runModal] == NSAlertSecondButtonReturn) [NSWorkspace.sharedWorkspace openURL:url];
}
@end
