// Geometry is always in the original PDF crop box, with the origin at bottom left.
// Rotation, zoom and scroll are display transforms. They must never change a pin.
static BOOL validRegion(NSArray *rect) {
    if (![rect isKindOfClass:NSArray.class] || rect.count!=4) return NO;
    for (NSNumber *v in rect) {
        if (![v isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)v)==CFBooleanGetTypeID() ||
            !isfinite(v.doubleValue) || v.doubleValue<0 || v.doubleValue>1) return NO;
    }
    return [rect[2] doubleValue]>0 && [rect[3] doubleValue]>0 &&
        [rect[0] doubleValue]+[rect[2] doubleValue]<=1.000000001 &&
        [rect[1] doubleValue]+[rect[3] doubleValue]<=1.000000001;
}

static BOOL validReaderCapture(NSDictionary *capture) {
    if (![capture isKindOfClass:NSDictionary.class] || capture.count!=3 || !validPin(capture[@"pin"])) return NO;
    NSArray *rects=capture[@"rects"];
    BOOL area=[capture[@"kind"] isEqual:@"area"];
    if (![rects isKindOfClass:NSArray.class] || !rects.count || rects.count>128 ||
        (area ? rects.count!=1 : ![capture[@"kind"] isEqual:@"text"])) return NO;
    for (NSArray *rect in rects) if (!validRegion(rect)) return NO;
    return YES;
}

static NSArray *normalizedRegion(CGRect bounds, CGRect crop) {
    CGRect box=CGRectIntersection(bounds,crop);
    if (CGRectIsEmpty(box) || CGRectIsEmpty(crop)) return nil;
    NSArray *result=@[@((box.origin.x-crop.origin.x)/crop.size.width),
                      @((box.origin.y-crop.origin.y)/crop.size.height),
                      @(box.size.width/crop.size.width), @(box.size.height/crop.size.height)];
    return validRegion(result) ? result : nil;
}

static CGRect pageRegion(NSArray *rect, CGRect crop) {
    return CGRectMake(crop.origin.x+[rect[0] doubleValue]*crop.size.width,
                      crop.origin.y+[rect[1] doubleValue]*crop.size.height,
                      [rect[2] doubleValue]*crop.size.width, [rect[3] doubleValue]*crop.size.height);
}

// Separate, mouse-transparent drawing layer. No PDFAnnotation or PDF writes.
@interface ReviewRegionView : NSView
@property (weak) PDFView *pdf;
@property (weak) NSClipView *clip;
@property PDFPage *page;
@property NSArray *rects;
@property (nonatomic) BOOL picking;
@property NSPoint start;
@property NSRect box;
@property (copy) void (^onPick)(PDFPage *,NSArray *);
@end

@implementation ReviewRegionView
- (void)observeScroll {
    NSClipView *clip=self.pdf.documentView.enclosingScrollView.contentView;
    if (self.clip==clip) return;
    NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
    if (self.clip) [center removeObserver:self name:NSViewBoundsDidChangeNotification object:self.clip];
    self.clip=clip;
    if (clip) {
        clip.postsBoundsChangedNotifications=YES;
        [center addObserver:self selector:@selector(redraw:) name:NSViewBoundsDidChangeNotification object:clip];
    }
}
- (void)redraw:(NSNotification *)note { if (self.rects.count) self.needsDisplay=YES; }
- (void)highlight:(NSArray *)rects page:(PDFPage *)page {
    self.page=page;
    self.rects=rects;
    if (page) [self observeScroll];
    self.needsDisplay=YES;
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (self.rects.count) self.needsDisplay=YES;
}
- (void)drawHighlight:(NSRect)rect {
    NSColor *ink=NSColor.systemOrangeColor;
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:rect xRadius:2 yRadius:2];
    [[ink colorWithAlphaComponent:0.18] setFill];
    [path fill];
    [ink setStroke]; path.lineWidth=1.5; [path stroke];
}
- (void)drawRect:(NSRect)dirty {
    if (self.picking) { [self drawHighlight:self.box]; return; }
    PDFPage *page=self.page;
    if (!page || page.document!=self.pdf.document) return;
    CGRect crop=[page boundsForBox:kPDFDisplayBoxCropBox];
    for (NSArray *rect in self.rects) {
        NSRect shown=[self convertRect:[self.pdf convertRect:pageRegion(rect,crop) fromPage:page] fromView:self.pdf];
        if (NSIntersectsRect(shown,dirty)) [self drawHighlight:shown];
    }
}
- (NSView *)hitTest:(NSPoint)p { return self.picking ? [super hitTest:p] : nil; }
- (BOOL)acceptsFirstResponder { return self.picking; }
- (void)resetCursorRects { if (self.picking) [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor]; }
- (void)setPicking:(BOOL)picking {
    _picking=picking;
    self.box=NSZeroRect;
    [self.window invalidateCursorRectsForView:self];
    if (picking) [self.window makeFirstResponder:self];
    else if (self.window.firstResponder==self) [self.window makeFirstResponder:self.pdf];
    self.needsDisplay=YES;
}
- (void)keyDown:(NSEvent *)event {
    if (self.picking && event.keyCode==53) [self cancelOperation:self];
    else [super keyDown:event];
}
- (void)cancelOperation:(id)sender { if (self.picking && self.onPick) self.onPick(nil,nil); }
- (void)mouseDown:(NSEvent *)event {
    self.start=[self convertPoint:event.locationInWindow fromView:nil];
    self.box=NSZeroRect;
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
    self.box=NSMakeRect(MIN(p.x,self.start.x),MIN(p.y,self.start.y),fabs(p.x-self.start.x),fabs(p.y-self.start.y));
    self.needsDisplay=YES;
}
- (void)mouseUp:(NSEvent *)event {
    if (!self.picking || !self.onPick) return;
    [self mouseDragged:event];
    PDFView *pdf=self.pdf;
    PDFPage *page=[pdf pageForPoint:[pdf convertPoint:self.start fromView:self] nearest:NO];
    NSArray *region=nil;
    PDFPage *end=[pdf pageForPoint:[pdf convertPoint:event.locationInWindow fromView:nil] nearest:NO];
    if (page && page==end && NSWidth(self.box)>=4 && NSHeight(self.box)>=4) {
        NSRect rect=[pdf convertRect:[pdf convertRect:self.box fromView:self] toPage:page];
        region=normalizedRegion(rect,[page boundsForBox:kPDFDisplayBoxCropBox]);
    }
    self.onPick(page,region);
}
@end

// Rasterize one selected page only. Bound the bitmap even for very large posters.
// Invert the actual draw transform so OCR line boxes also work on rotated scans.
static CGImageRef copyPageImage(PDFPage *page, CGAffineTransform *toPDF) {
    CGPDFPageRef source=page.pageRef;
    if (!source) return NULL;
    CGRect crop=[page boundsForBox:kPDFDisplayBoxCropBox];
    CGFloat width=crop.size.width, height=crop.size.height;
    if (page.rotation%180) { width=crop.size.height; height=crop.size.width; }
    if (!isfinite(width) || !isfinite(height) || width<1 || height<1) return NULL;
    CGFloat scale=MIN(4.0,2560.0/MAX(width,height));
    size_t w=MAX(1,round(width*scale)), h=MAX(1,round(height*scale));
    CGRect bounds=CGRectMake(0,0,w,h);
    // Quartz's drawing transform can shrink pages but does not enlarge small ones.
    CGRect native=CGRectMake(0,0,width,height);
    CGAffineTransform nativeDraw=CGPDFPageGetDrawingTransform(source,kCGPDFCropBox,native,0,true);
    CGAffineTransform draw=CGAffineTransformConcat(nativeDraw,CGAffineTransformMakeScale(w/width,h/height));
    *toPDF=CGAffineTransformInvert(draw);
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx=CGBitmapContextCreate(NULL,w,h,8,0,space,(CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(space);
    if (!ctx) return NULL;
    CGContextSetRGBFillColor(ctx,1,1,1,1);
    CGContextFillRect(ctx,bounds);
    CGContextConcatCTM(ctx,draw);
    CGContextDrawPDFPage(ctx,source);
    CGImageRef image=CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return image;
}

static NSArray *recognizePage(PDFPage *page, VNRecognizeTextRequest *request) {
    CGAffineTransform toPDF;
    CGImageRef image=copyPageImage(page,&toPDF);
    if (!image) return nil;
    NSUInteger w=CGImageGetWidth(image), h=CGImageGetHeight(image);
    VNImageRequestHandler *handler=[[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    CGImageRelease(image);
    if (![handler performRequests:@[request] error:nil]) return nil;
    NSMutableArray *lines=[NSMutableArray array];
    for (VNRecognizedTextObservation *observation in request.results) {
        NSString *text=[observation topCandidates:1].firstObject.string;
        CGRect box=VNImageRectForNormalizedRect(observation.boundingBox,w,h);
        NSArray *region=normalizedRegion(CGRectApplyAffineTransform(box,toPDF),[page boundsForBox:kPDFDisplayBoxCropBox]);
        if (region && text.length) [lines addObject:@{@"text":text,@"region":region}];
        if (lines.count>=1000) break;
    }
    return lines;
}
