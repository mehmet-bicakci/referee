#import <Cocoa/Cocoa.h>
#import <PDFKit/PDFKit.h>
#import "reader.m"

// The headless test runner has no hardware tile surface. Replace only the
// PDFView, retaining PDFKit parsing, the reader picker and page validation.
@interface HeadlessView : NSView
@property (nonatomic) PDFDocument *document;
@property PDFPage *currentPage;
@property PDFSelection *currentSelection;
@property NSRect revealed;
@property BOOL autoScales;
@end
@implementation HeadlessView
- (void)setDocument:(PDFDocument *)document {
    _document=document;
    self.currentPage=document.pageCount ? [document pageAtIndex:0] : nil;
}
- (void)goToRect:(NSRect)rect onPage:(PDFPage *)page {self.revealed=rect;self.currentPage=page;}
- (void)goToPage:(PDFPage *)page {self.currentPage=page;}
- (BOOL)canGoToPreviousPage {return NO;}
- (BOOL)canGoToNextPage {return NO;}
- (void)clearSelection {}
@end
@interface HeadlessReader : ReviewReader
@end
@implementation HeadlessReader
- (void)buildControls {
    [super buildControls];
    self.pdf=(PDFView *)(id)HeadlessView.new;
}
@end

static NSUInteger tests;
#define CHECK(b) do{if (!(b)){NSLog(@"check failed at %d: %s",__LINE__,#b); exit(1);} tests++;}while(0)

static NSData *PDF(NSArray<NSString *> *strings) {
    CGRect rect=CGRectMake(0,0,660,800);
    NSMutableData *data=NSMutableData.data;
    CGDataConsumerRef out=CGDataConsumerCreateWithCFData((__bridge CFMutableDataRef)data);
    CGContextRef ctx=CGPDFContextCreate(out,&rect,nil);
    for (NSString *s in strings) {
        CGPDFContextBeginPage(ctx,NULL);
        NSGraphicsContext *g=[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext=g;
        if(s.length) [s drawAtPoint:NSMakePoint(10,700) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:11]}];
        else NSRectFill(NSMakeRect(0,0,100,100));
        [NSGraphicsContext restoreGraphicsState];
        CGPDFContextEndPage(ctx);
    }
    CGPDFContextClose(ctx);
    CGContextRelease(ctx);
    CGDataConsumerRelease(out);
    return data;
}

static void waitUntil(BOOL(^predicate)(void)) {
    NSDate *timeout=[NSDate dateWithTimeIntervalSinceNow:20];
    while (!predicate() && [timeout timeIntervalSinceNow]>0) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    CHECK(predicate());
}
static NSDictionary *search(ReviewReader *reader, NSString *query) {
    __block NSDictionary *response;
    [reader linkedEvidenceForQuestion:query hint:@"" phrase:@"" completion:^(NSDictionary *res){response=res;}];
    waitUntil(^BOOL{return response!=nil;});
    CHECK(!response[@"error"]);
    return response;
}
static NSDictionary *verify(ReviewReader *reader, NSArray *pins) {
    NSDictionary *before=reader.pinCurrentPage;
    NSString *path=reader.currentPath;
    __block NSDictionary *response;
    [reader verifySourcePins:pins completion:^(NSDictionary *result){response=result;}];
    waitUntil(^BOOL{return response!=nil;});
    CHECK([reader.currentPath isEqual:path] && [reader.pinCurrentPage isEqual:before]);
    return response;
}
static NSString *openPin(ReviewReader *reader, NSDictionary *pin) {
    __block NSString *response;
    [reader openPinnedPage:pin completion:^(NSString *message){response=message;}];
    waitUntil(^BOOL{return response!=nil;});
    return response;
}
static NSArray *sources(NSArray *names) {
    NSMutableArray *out=NSMutableArray.array;
    for(NSString *name in names)[out addObject:@{@"path":name}];
    return out;
}
static void put(NSURL *root,NSString *name,NSData *bytes) {
    CHECK([bytes writeToURL:[root URLByAppendingPathComponent:name] atomically:YES]);
}

static NSDictionary *readPage(ReviewReader *reader) {
    __block NSDictionary *response;
    [reader currentPageText:^(NSDictionary *result) {response=result;}];
    waitUntil(^BOOL{return response!=nil;});
    return response;
}
static NSString *openCapture(ReviewReader *reader,NSDictionary *capture) {
    __block NSString *response;
    [reader openCapture:capture completion:^(NSString *message){response=message;}];
    waitUntil(^BOOL{return response!=nil;});
    return response;
}

static BOOL nearRect(CGRect a,CGRect b) {
    return fabs(a.origin.x-b.origin.x)<1e-8 && fabs(a.origin.y-b.origin.y)<1e-8 &&
        fabs(a.size.width-b.size.width)<1e-8 && fabs(a.size.height-b.size.height)<1e-8;
}

static NSDictionary *testReaderTools(ReviewReader *reader,NSData *paper) {
    HeadlessView *surface=(HeadlessView *)(id)reader.pdf;
    CGRect crop=CGRectMake(-33,50,500,700), rect=CGRectMake(10,110,200,140);
    NSArray *norm=normalizedRegion(rect,crop);
    CHECK(validRegion(norm) && nearRect(pageRegion(norm,crop),rect));
    CHECK(!normalizedRegion(CGRectMake(500,500,10,10),crop));
    CHECK(nearRect(pageRegion(normalizedRegion(CGRectMake(-99,30,100,100),crop),crop),CGRectMake(-33,50,34,80)));
    CHECK(!validRegion(@[@0,@0,@0,@1]));
    CHECK(!validRegion(@[@0,@0,@YES,@1]));
    CHECK(!validRegion(@[@0,@0,@1,@(NAN)]));
    CHECK(!validRegion(@[@0.8,@0,@0.3,@1]));
    CHECK(!validRegion(@[@0,@0,@0.3,@"0.9"]));
    __block NSDictionary *capture, *position, *stale;
    reader.onCapture=^(NSDictionary *result){capture=result;};
    reader.onReadingPosition=^(NSDictionary *pin){position=pin;};
    [reader currentPageText:^(NSDictionary *result) {stale=result;}];
    [reader showPage:2];
    waitUntil(^BOOL{return stale!=nil;});
    CHECK(stale[@"error"] && !stale[@"text"]);
    CHECK([position isEqual:reader.pinCurrentPage] && [position[@"page"] isEqual:@2]);
    NSDictionary *excerpt=readPage(reader);
    CHECK([excerpt[@"pin"] isEqual:position] && [excerpt[@"text"] containsString:@"pupil level"] && ![excerpt[@"truncated"] boolValue]);
    [reader showPage:3];
    CHECK(readPage(reader)[@"error"]!=nil);
    [reader showPage:2];
    surface.currentSelection=[reader.pdf.currentPage selectionForRange:NSMakeRange(0,7)];
    [reader captureSelection:nil];
    CHECK(validReaderCapture(capture) && [capture[@"kind"] isEqual:@"text"] && [capture[@"pin"] isEqual:position]);
    CHECK(capture.count==3 && !capture[@"text"] && !capture[@"path"]);
    NSDictionary *selection=capture;
    capture=nil;
    [reader togglePicking:nil];
    CHECK(reader.regions.picking);
    reader.regions.onPick(reader.pdf.currentPage,norm);
    CHECK(!reader.regions.picking && validReaderCapture(capture) && [capture[@"kind"] isEqual:@"area"]);
    CHECK([capture[@"rects"] isEqual:@[norm]]);
    NSDictionary *area=capture;
    [reader clearHighlight:nil];
    CHECK(!reader.regions.rects.count);
    [reader showPage:1];
    CHECK([openCapture(reader,selection) containsString:@"opened pinned page 2"]);
    CHECK([reader.regions.rects isEqual:selection[@"rects"]] && reader.regions.page==surface.currentPage);
    CHECK(!NSIsEmptyRect(surface.revealed) && [position[@"page"] isEqual:@2]);
    CHECK([openCapture(reader,area) containsString:@"opened pinned page 2"]);
    CHECK([reader.regions.rects isEqual:area[@"rects"]]);
    CHECK(!reader.pdf.currentPage.annotations.count && [[NSData dataWithContentsOfFile:reader.currentPath] isEqualToData:paper]);
    NSMutableDictionary *bad=[area mutableCopy];
    bad[@"rects"]=@[norm,norm];
    CHECK([openCapture(reader,bad) containsString:@"could not be verified"]);
    bad[@"rects"]=@[norm];
    bad[@"text"]=@"forbidden";
    CHECK([openCapture(reader,bad) containsString:@"could not be verified"]);
    // The local scan panel may send only geometry, never text or an image.
    reader.ocrPage=reader.pdf.currentPage;
    reader.ocrLines=@[@{@"text":@"Half of the pupils",@"region":norm},
                      @{@"text":@"İstanbul estimate",@"region":@[@0,@0,@0.5,@0.5]}];
    [reader filterScan:nil];
    CHECK(reader.ocrMatches.count==2);
    [reader moveScan:reader.ocrNext];
    CHECK([reader.ocrLine.stringValue containsString:@"estimate"]);
    reader.ocrQuery.stringValue=@"PUPILS";
    [reader filterScan:nil];
    CHECK(reader.ocrMatches.count==1 && [reader.ocrLine.stringValue containsString:@"pupils"]);
    capture=nil;
    [reader pinScan:nil];
    CHECK([capture isEqual:area]);
    [reader closeScan:nil];
    CHECK(!reader.ocrLines && !reader.ocrMatches && !reader.ocrLine.stringValue.length && !reader.ocrQuery.stringValue.length);
    CGAffineTransform inverse;
    CGImageRef image=copyPageImage(reader.pdf.currentPage,&inverse);
    CHECK(image && CGImageGetWidth(image)<=2560 && CGImageGetHeight(image)<=2560);
    CGRect mapped=CGRectApplyAffineTransform(CGRectMake(0,0,CGImageGetWidth(image),CGImageGetHeight(image)),inverse);
    CHECK(fabs(mapped.size.width-660)<1 && fabs(mapped.size.height-800)<1);
    CGImageRelease(image);
    PDFDocument *rotated=[[PDFDocument alloc] initWithData:paper];
    PDFPage *source=[rotated pageAtIndex:0];
    CGRect offsetCrop=CGRectMake(10,30,500,700);
    [source setBounds:offsetCrop forBox:kPDFDisplayBoxCropBox];
    source.rotation=90;
    PDFDocument *roundTrip=[[PDFDocument alloc] initWithData:rotated.dataRepresentation];
    PDFPage *turned=[roundTrip pageAtIndex:0];
    CHECK(turned.rotation==90 && nearRect([turned boundsForBox:kPDFDisplayBoxCropBox],offsetCrop));
    image=copyPageImage(turned,&inverse);
    CHECK(image && CGImageGetWidth(image)>CGImageGetHeight(image));
    mapped=CGRectApplyAffineTransform(CGRectMake(0,0,CGImageGetWidth(image),CGImageGetHeight(image)),inverse);
    CHECK(nearRect(mapped,offsetCrop));
    CGImageRelease(image);
    // Exercise the real asynchronous Vision request and the unavailable path.
    // REFEREE_TEST_VISION=1 requires successful recognition on a graphical Mac.
    if (![NSProcessInfo.processInfo.environment[@"REFEREE_TEST_SKIP_LIVE_VISION"] isEqual:@"1"]) {
    [reader readScan:nil];
    waitUntil(^BOOL{return reader.ocrRequest==nil;});
    if (reader.ocrLines.count || [NSProcessInfo.processInfo.environment[@"REFEREE_TEST_VISION"] isEqual:@"1"]) {
        CHECK(reader.ocrLines.count>0);
        reader.ocrQuery.stringValue=@"Allocation";
        [reader filterScan:nil];
        CHECK(reader.ocrMatches.count>0);
    } else {
        CHECK([reader.ocrLine.stringValue containsString:@"recognition unavailable"]);
        CHECK(!reader.ocrPin.enabled && reader.ocrButton.enabled);
        NSLog(@"Vision unavailable. Verified fallback and geometry only.");
    }
    [reader closeScan:nil];
    [reader readScan:nil];
    VNRecognizeTextRequest *live=reader.ocrRequest;
    [reader expireScan:[VNRecognizeTextRequest new]];
    CHECK(live && reader.ocrRequest==live);
    [reader expireScan:live];
    CHECK(!reader.ocrRequest && reader.ocrButton.enabled && reader.scanBar.hidden);
    [reader readScan:nil];
    [reader closeScan:nil];
    CHECK(!reader.ocrRequest && !reader.ocrLines && reader.scanBar.hidden);
    }
    reader.onCapture=nil;
    reader.onReadingPosition=nil;
    [reader showPage:1];
    return area;
}

int main(int argc, const char **argv){
  @autoreleasepool {
    [NSApplication sharedApplication];
    if (argc!=2) return 2;
    NSURL *root=[NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
    if (![root.lastPathComponent hasPrefix:@"referee-linked-"] ||
        ![NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:NO attributes:nil error:nil]) return 2;
    NSString *main=@"manuscript.pdf",*supp=@"supplement_1.pdf";
    NSData *paper=PDF(@[@"Abstract. Students were individually randomized.",@"Methods. Allocation was randomized at the pupil level.",@""]);
    NSData *appendix=PDF(@[@"Supplementary materials",@"Appendix. Allocation was by classroom, not by student."]);
    NSData *revision=PDF(@[@"Unrelated material."]);
    NSData *report=PDF(@[@"Allocation secret in the editor letter."]);
    put(root,main,paper);put(root,supp,appendix);put(root,@"copy.pdf",appendix);put(root,@"editor_letter.pdf",report);
    put(root,@"overview.csv",[@"x" dataUsingEncoding:NSUTF8StringEncoding]);
    put(root,@"blank.pdf",PDF(@[@""]));
    NSMutableArray *many=NSMutableArray.array;
    for (int i=0;i<241;i++) [many addObject:i==240 ? @"Allocation is unknowable" : @""];
    put(root,@"long.pdf",PDF(many));
    NSArray *names=@[main,supp,@"editor_letter.pdf",@"copy.pdf",@"overview.csv",@"missing.pdf",@"blank.pdf",@"long.pdf"];
    ReviewReader *reader=[[HeadlessReader alloc]initWithRoot:root sources:sources(names)];
    CHECK([reader.currentPath.lastPathComponent isEqual:main]);
    // A replacement may look identical in the reader list and have the same number
    // of leaves. It must not satisfy a pin even when the pinned file was open.
    NSString *sameName=@"round-two-supplement.pdf";
    NSData *fixtureA=PDF(@[@"Supplement", @"24 classrooms were allocated.", @"Further details"]);
    NSData *fixtureB=PDF(@[@"Supplement", @"Allocation was still undecided.", @"24 classrooms were allocated."]);
    put(root,sameName,fixtureA);
    HeadlessReader *same=[[HeadlessReader alloc]initWithRoot:root sources:sources(@[sameName,@"identical-relink.pdf"])];
    [same showPage:2];
    NSDictionary *exact=same.pinCurrentPage;
    CHECK([exact[@"page"] isEqual:@2] && [exact[@"label"] isEqual:sameName]);
    CHECK([readPage(same)[@"text"] containsString:@"24 classrooms"]);
    CHECK([verify(same,@[exact])[@"available"] isEqual:@[exact]]);
    put(root,sameName,fixtureB);
    CHECK([[[PDFDocument alloc] initWithData:fixtureB] pageCount]==3);
    CHECK(![verify(same,@[exact])[@"available"] count]);
    CHECK([openPin(same,exact) containsString:@"no page was opened"]);
    CHECK(readPage(same)[@"error"]!=nil);
    put(root,@"identical-relink.pdf",fixtureA);
    CHECK([verify(same,@[exact])[@"available"] isEqual:@[exact]]);
    CHECK([openPin(same,exact) containsString:@"opened pinned page 2"]);
    CHECK([same.currentPath.lastPathComponent isEqual:@"identical-relink.pdf"]);
    CHECK([readPage(same)[@"text"] containsString:@"24 classrooms"]);
    NSDictionary *firstArea=testReaderTools(reader,paper);
    put(root,main,revision);
    CHECK([openCapture(reader,firstArea) containsString:@"no page was opened"]);
    CHECK(readPage(reader)[@"error"]!=nil);
    put(root,main,paper);
    CHECK([localSearchRole(@"registered report.pdf",nil) isEqual:@"pdf"]);
    CHECK(!localSearchRole(@"review_report.pdf",nil));
    CHECK(!localSearchRole(@"unknown.pdf",@"author response"));
    CHECK([localSearchRole(@"unknown.pdf",@"supplement") isEqual:@"supplement"]);
    NSDate *started=NSDate.date;
    NSDictionary *r=search(reader,@"What was the unit of allocation?");
    double elapsed=-started.timeIntervalSinceNow;
    NSArray *cov=r[@"coverage"],*ex=r[@"exclusions"],*leads=r[@"leads"];
    CHECK([r[@"scope"] isEqual:@"linked"]);
    CHECK(cov.count==4 && ex.count==4 && [r[@"readable"] integerValue]==4);
    CHECK([cov[0][@"label"] isEqual:main] && [cov[0][@"displayed"] boolValue]);
    CHECK([cov[1][@"label"] isEqual:supp] && [cov[1][@"role"] isEqual:@"supplement"] && ![cov[1][@"displayed"] boolValue]);
    CHECK([cov[0][@"emptyPages"] isEqual:@[@3]]);
    CHECK([cov[2][@"readable"] integerValue]==0 && [cov[2][@"emptyPages"] isEqual:@[@1]]);
    CHECK([cov[3][@"pages"] integerValue]==240 && [cov[3][@"totalPages"] integerValue]==241 && [cov[3][@"capped"] boolValue]);
    CHECK([cov[3][@"matchedPages"] count]==0);
    CHECK(leads.count>=3);
    CHECK([leads[0][@"pin"][@"sha256"] isEqual:pinDigest(paper)]);
    CHECK([leads[1][@"pin"][@"sha256"] isEqual:pinDigest(appendix)]);
    CHECK([leads[1][@"pin"][@"page"] integerValue]==2);
    CHECK([leads[1][@"text"] containsString:@"not by student"]);
    CHECK([leads[1][@"role"] isEqual:@"supplement"]);
    NSString *json=[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:r options:0 error:nil] encoding:NSUTF8StringEncoding];
    CHECK(![json containsString:@"Allocation secret"] && ![json containsString:@"extracted"] && ![json containsString:@"private/tmp"]);
    CHECK([json containsString:@"identical PDF"] && [json containsString:@"appears to be a report"] && [json containsString:@"unavailable"]);
    CHECK([openPin(reader,leads[1][@"pin"]) containsString:@"opened pinned page 2"]);
    CHECK([reader.pinCurrentPage isEqual:leads[1][@"pin"]]);
    NSDictionary *first=leads[0][@"pin"], *second=leads[1][@"pin"], *third=leads[2][@"pin"];
    NSArray *expected=@[first,second,third];
    NSMutableDictionary *badPage=[second mutableCopy];
    badPage[@"page"]=@3;
    NSDictionary *batch=verify(reader,@[first,second,third,first,badPage]);
    CHECK(!batch[@"error"] && [batch[@"available"] isEqual:expected]);
    badPage[@"page"]=@0;
    NSDictionary *invalid=verify(reader,@[first,badPage]);
    CHECK(invalid[@"error"] && ![invalid[@"available"] count]);
    put(root,supp,revision);put(root,@"copy.pdf",revision);
    NSArray *without=@[first,third];
    CHECK([verify(reader,expected)[@"available"] isEqual:without]);
    CHECK([openPin(reader,leads[1][@"pin"]) containsString:@"no page was opened"]);
    NSDictionary *changed=search(reader,@"Allocation");
    CHECK([[changed[@"exclusions"] valueForKey:@"reason"] containsObject:@"file changed since opening · reopen it before checking"]);
    put(root,@"copy.pdf",appendix);
    CHECK([verify(reader,expected)[@"available"] isEqual:expected]);
    CHECK([openPin(reader,leads[1][@"pin"]) containsString:@"opened pinned page 2"]);
    CHECK([reader.currentPath.lastPathComponent isEqual:@"copy.pdf"]);
    CHECK(![search(reader,@"halocarbon")[@"leads"] count]);
    CHECK([search(reader,@"unknowable")[@"leads"] count]==0);
    CHECK([search(reader,@"student")[@"leads"] count]>0);
    __block NSDictionary *single;
    [reader evidenceForQuestion:@"student" hint:@"" phrase:@"" completion:^(NSDictionary *res){single=res;}];
    waitUntil(^BOOL{return single!=nil;});
    CHECK([single[@"matchedPages"] isEqual:@[@2]]);
    CHECK([single[@"documentPin"][@"sha256"] isEqual:pinDigest(appendix)]);
    __block NSDictionary *stale,*stalePins;
    [reader verifySourcePins:expected completion:^(NSDictionary *result){stalePins=result;}];
    [reader linkedEvidenceForQuestion:@"allocation" hint:@"" phrase:@"" completion:^(NSDictionary *res){stale=res;}];
    [reader restorePaths:@[[root URLByAppendingPathComponent:@"other.pdf"].path]];
    waitUntil(^BOOL{return stale!=nil;});
    CHECK([stale[@"error"] containsString:@"linked files changed"]);
    waitUntil(^BOOL{return stalePins!=nil;});
    CHECK(stalePins[@"error"] && ![stalePins[@"available"] count]);
    NSMutableArray *extra=NSMutableArray.array;
    for (int i=0;i<10;i++) {
        NSString *name=[NSString stringWithFormat:@"supplement%d.pdf",i];
        [extra addObject:name];
        put(root,name,PDF(@[[NSString stringWithFormat:@"Allocation details for %d",i]]));
    }
    ReviewReader *large=[[HeadlessReader alloc]initWithRoot:root sources:sources(extra)];
    NSDictionary *limited=search(large,@"Allocation");
    CHECK([limited[@"coverage"] count]==8 && [limited[@"exclusions"] count]==2 && [limited[@"leads"] count]==8);
    CHECK([limited[@"exclusions"][0][@"reason"] containsString:@"eight distinct PDFs"]);
    // Known correspondence and byte-identical aliases must stay
    // out of linked PDF search even when currently displayed.
    put(root,supp,appendix);
    NSString *letter=@"editor_letter.pdf", *opaque=@"documentA.pdf";
    put(root,opaque,report);
    ReviewReader *fallback=[[HeadlessReader alloc] initWithRoot:root sources:sources(@[letter,supp,main])];
    CHECK([fallback.currentPath.lastPathComponent isEqual:letter]);
    NSDictionary *fallbackSearch=search(fallback,@"allocation");
    CHECK([fallbackSearch[@"coverage"] count]==2 && [fallbackSearch[@"exclusions"] count]==1);
    CHECK([NSSet setWithArray:[fallbackSearch[@"coverage"] valueForKey:@"label"]].count==2);
    ReviewReader *suppOnly=[[HeadlessReader alloc] initWithRoot:root sources:sources(@[supp,letter])];
    CHECK([search(suppOnly,@"allocation")[@"coverage"] count]==1);
    ReviewReader *registered=[[HeadlessReader alloc] initWithRoot:root sources:sources(@[opaque,main,supp])];
    CHECK([registered.currentPath.lastPathComponent isEqual:opaque]);
    for (NSString *role in @[@"author response",@"correspondence",@"report",@"response"]) {
        registered.keptByPath=@{registered.currentPath:@{@"hash":pinDigest(report),@"label":opaque,@"role":role}};
        NSDictionary *res=search(registered,@"allocation");
        CHECK([res[@"coverage"] count]==2 && [res[@"exclusions"] count]==1);
        CHECK([res[@"exclusions"][0][@"label"] isEqual:opaque]);
    }
    NSString *alias=@"extra_supplement.pdf";
    put(root,alias,report);
    ReviewReader *duplicate=[[HeadlessReader alloc] initWithRoot:root sources:sources(@[main,alias,opaque])];
    duplicate.keptByPath=registered.keptByPath;
    CHECK([search(duplicate,@"allocation")[@"coverage"] count]==1);
    // Two aliases for a previous manuscript must not look like a current supplement.
    duplicate.currentManuscript=duplicate.currentPath;
    duplicate.keptByPath=@{registered.currentPath:@{@"hash":pinDigest(report),@"label":opaque,@"role":@"manuscript"},
        duplicate.currentPath:@{@"hash":pinDigest(paper),@"label":main,@"role":@"manuscript"}};
    CHECK([search(duplicate,@"allocation")[@"coverage"] count]==1);
    // A verified, differently named kept file can satisfy an old pin. A
    // mismatching hash in the kept index must not validate those same bytes.
    ReviewReader *kept=[[HeadlessReader alloc] initWithRoot:root sources:sources(@[@"copy.pdf"])];
    kept.keptByPath=@{kept.currentPath:@{@"hash":pinDigest(appendix),@"label":@"copy.pdf"}};
    CHECK([verify(kept,expected)[@"available"] isEqual:@[second]]);
    kept.keptByPath=@{kept.currentPath:@{@"hash":pinDigest(paper),@"label":@"copy.pdf"}};
    CHECK(![verify(kept,expected)[@"available"] count]);
    NSLog(@"%lu checks passed; initial linked search took %.2fs",tests,elapsed);
  }
  return 0;
}
