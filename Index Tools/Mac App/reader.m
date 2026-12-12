#import "reader.h"
#import <PDFKit/PDFKit.h>
#import <Quartz/Quartz.h>
#import <CommonCrypto/CommonDigest.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <unistd.h>

// Read one bounded, local snapshot. Hash and display those same bytes, even
// if another PDF replaces this path while the reviewer is reading.
static NSData *bookmarkSnapshot(NSString *path, NSString *archivePrefix) {
    if (![path.pathExtension.lowercaseString isEqual:@"pdf"]) return nil;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return nil;
    @try {
        struct stat info;
        struct statfs volume;
        if (fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_size < 1 || info.st_size > 128*1024*1024 ||
            fstatfs(fd, &volume) || !(volume.f_flags & MNT_LOCAL)) return nil;
        if (archivePrefix) {
            char resolved[PATH_MAX];
            if (fcntl(fd, F_GETPATH, resolved) < 0 ||
                ![[NSString stringWithUTF8String:resolved].stringByResolvingSymlinksInPath hasPrefix:archivePrefix]) return nil;
        }
        NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)info.st_size];
        NSUInteger offset = 0;
        while (offset < data.length) {
            ssize_t n = read(fd, (uint8_t *)data.mutableBytes + offset, data.length - offset);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) return nil;
            offset += (NSUInteger)n;
        }
        struct stat after;
        if (fstat(fd, &after) || after.st_size != info.st_size ||
            info.st_mtimespec.tv_sec != after.st_mtimespec.tv_sec ||
            info.st_mtimespec.tv_nsec != after.st_mtimespec.tv_nsec) return nil;
        return data;
    } @finally {
        close(fd);
    }
}

static NSString *bookmarkDigest(NSData *data) {
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    NSMutableString *result = [NSMutableString stringWithCapacity:64];
    for (NSUInteger i = 0; i < sizeof(hash); i++) [result appendFormat:@"%02x", hash[i]];
    return result;
}

static BOOL validBookmark(NSDictionary *item) {
    if (![item isKindOfClass:NSDictionary.class] || item.count != 3) return NO;
    NSNumber *page = item[@"page"];
    NSString *label = item[@"label"], *hash = item[@"sha256"];
    return [page isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)page) != CFBooleanGetTypeID() &&
        page.integerValue >= 1 && page.integerValue <= 1000000 && page.doubleValue == page.integerValue &&
        [label isKindOfClass:NSString.class] && label.length && label.length <= 255 && ![label containsString:@"/"] &&
        [label rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound &&
        [hash isKindOfClass:NSString.class] && hash.length == 64 &&
        [hash rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet].location == NSNotFound;
}

@interface ReviewReader () <PDFDocumentDelegate, PDFViewDelegate>
@property NSMutableOrderedSet<NSString *> *files;
@property NSUInteger indexedCount;
@property NSMutableDictionary<NSString *, NSNumber *> *pages;
@property NSString *selectedPath;
@property NSString *archivePrefix, *displayedHash;
@property dispatch_queue_t bookmarkQueue;
@property (atomic) NSUInteger bookmarkRequest;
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
@end

@implementation ReviewReader

- (instancetype)initWithRoot:(NSURL *)root sources:(NSArray *)sources {
    self = [super initWithFrame:NSMakeRect(0, 0, 500, 700)];
    if (!self) return nil;
    _files = [NSMutableOrderedSet orderedSet];
    _pages = [NSMutableDictionary dictionary];
    _matches = [NSMutableArray array];
    NSString *base = root.path.stringByResolvingSymlinksInPath;
    _archivePrefix = [base stringByAppendingString:@"/"];
    _bookmarkQueue = dispatch_queue_create("referee.pdf.bookmarks", DISPATCH_QUEUE_SERIAL);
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

- (void)buildControls {
    self.picker = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.picker.target = self;
    self.picker.action = @selector(selectFile:);
    self.picker.accessibilityLabel = @"manuscript and supplements";
    self.picker.cell.lineBreakMode = NSLineBreakByTruncatingMiddle;
    NSButton *add = [self button:@"paperclip" label:@"link local manuscript or supplements" action:@selector(addFiles:)];
    self.unlinkButton = [self button:@"minus.circle" label:@"unlink this added file" action:@selector(unlink:)];
    self.revealButton = [self button:@"folder" label:@"show in finder" action:@selector(reveal:)];
    NSStackView *files = [NSStackView stackViewWithViews:@[self.picker, add, self.unlinkButton, self.revealButton]];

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

    NSStackView *layout = [NSStackView stackViewWithViews:@[files, self.searchBar, self.canvas, self.navigation]];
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
    return [self.files.array subarrayWithRange:NSMakeRange(self.indexedCount, self.files.count - self.indexedCount)];
}

- (void)restorePaths:(NSArray *)paths {
    [self.files removeObjectsInRange:NSMakeRange(self.indexedCount, self.files.count - self.indexedCount)];
    if ([paths isKindOfClass:NSArray.class]) {
        for (NSString *path in paths) {
            if ([path isKindOfClass:NSString.class] && [path hasPrefix:@"/"]) [self.files addObject:path.stringByStandardizingPath];
        }
    }
    NSString *first = self.files.firstObject;
    for (NSString *path in self.files) {
        if ([path.pathExtension.lowercaseString isEqual:@"pdf"] && [NSFileManager.defaultManager isReadableFileAtPath:path]) {
            first = path;
            break;
        }
    }
    [self reloadPicker:first];
}

- (void)reloadPicker:(NSString *)path {
    [self.picker removeAllItems];
    NSUInteger number = 0;
    for (NSString *item in self.files) {
        NSString *title = [NSString stringWithFormat:@"%lu  ·  %@", (unsigned long)++number, item.lastPathComponent];
        [self.picker addItemWithTitle:title];
        self.picker.lastItem.toolTip = item;
    }
    if (path) [self.picker selectItemAtIndex:[self.files indexOfObject:path]];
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

- (void)unlink:(id)sender {
    if (!self.selectedPath || [self.files indexOfObject:self.selectedPath] < self.indexedCount) return;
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
    [self loadSelectionWithVerifiedPDF:nil bookmark:nil];
}

- (void)loadSelectionWithVerifiedPDF:(PDFDocument *)verified bookmark:(NSDictionary *)bookmark {
    self.bookmarkRequest++;
    self.displayedHash = nil;
    PDFDocument *old = self.pdf.document;
    if (old && self.pdf.currentPage) self.pages[self.selectedPath] = @([old indexForPage:self.pdf.currentPage]);
    old.delegate = nil;
    [old cancelFindString];
    self.pdf.document = nil;
    self.pdf.hidden = self.navigation.hidden = YES;
    self.preview.previewItem = nil;
    self.preview.hidden = YES;
    self.query = self.pending = nil;
    [self resetMatches];
    self.selectedPath = self.files.count ? self.files[self.picker.indexOfSelectedItem] : nil;
    self.picker.toolTip = self.selectedPath;
    self.revealButton.enabled = self.selectedPath != nil;
    self.unlinkButton.enabled = self.selectedPath && self.picker.indexOfSelectedItem >= (NSInteger)self.indexedCount;
    self.message.hidden = NO;
    self.searchBar.hidden = !self.search.stringValue.length;
    self.hits.stringValue = @"select a pdf";
    if (!self.selectedPath) {
        self.message.stringValue = @"link a manuscript or supplement with the paperclip above.";
        return;
    }
    NSURL *url = [NSURL fileURLWithPath:self.selectedPath];
    BOOL indexed = self.picker.indexOfSelectedItem < (NSInteger)self.indexedCount;
    if (indexed && ![self.selectedPath.stringByResolvingSymlinksInPath hasPrefix:self.archivePrefix]) {
        self.message.stringValue = @"source moved outside the archive. link the file explicitly to open it.";
        return;
    }
    NSNumber *regular = nil;
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue ||
        ![NSFileManager.defaultManager isReadableFileAtPath:self.selectedPath]) {
        self.message.stringValue = @"file unavailable. check its location and download it in finder, then select it again.";
        return;
    }
    if (![url.pathExtension.lowercaseString isEqual:@"pdf"]) {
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
    NSData *snapshot = verified ? nil : bookmarkSnapshot(self.selectedPath, indexed ? self.archivePrefix : nil);
    PDFDocument *document = verified ?: (snapshot ? [[PDFDocument alloc] initWithData:snapshot] :
                                                    [[PDFDocument alloc] initWithURL:url]);
    if (document.isLocked || !document.pageCount) {
        self.message.stringValue = document.isLocked ? @"this pdf is locked. link an unlocked local copy to read it." :
            @"this pdf could not be read. check the file in finder.";
        return;
    }
    self.message.hidden = YES;
    self.pdf.hidden = self.navigation.hidden = self.searchBar.hidden = NO;
    self.displayedHash = verified ? bookmark[@"sha256"] : (snapshot ? bookmarkDigest(snapshot) : nil);
    self.pdf.document = document;
    self.pdf.autoScales = YES;
    document.delegate = self;
    NSUInteger page = verified ? [bookmark[@"page"] unsignedIntegerValue] - 1 :
        [self.pages[self.selectedPath] unsignedIntegerValue];
    if (verified) self.search.stringValue = @"";
    if (page && page < document.pageCount) [self.pdf goToPage:[document pageAtIndex:page]];
    [self pageChanged:nil];
    [self findTerm:self.search.stringValue];
}

- (NSDictionary *)currentBookmark {
    PDFDocument *document = self.pdf.document;
    if (!document || !self.pdf.currentPage || !self.displayedHash || !self.selectedPath.length) return nil;
    NSUInteger index = [document indexForPage:self.pdf.currentPage];
    if (index >= document.pageCount) return nil;
    NSDictionary *item = @{@"sha256":self.displayedHash, @"page":@(index + 1), @"label":self.selectedPath.lastPathComponent};
    return validBookmark(item) ? item : nil;
}

- (void)openBookmark:(NSDictionary *)bookmark completion:(void (^)(NSString *message))completion {
    NSUInteger request = ++self.bookmarkRequest;
    if (!validBookmark(bookmark)) {
        completion(@"invalid page bookmark. select the source again.");
        return;
    }
    // Never use a saved label as a path. Only look in files already linked
    // to this review. A renamed file can match, a different edition cannot.
    NSArray<NSString *> *paths = [NSArray arrayWithArray:self.files.array];
    bookmark = [bookmark copy];
    NSUInteger indexed = self.indexedCount;
    NSString *prefix = self.archivePrefix;
    __weak ReviewReader *weak = self;
    dispatch_async(self.bookmarkQueue, ^{
        NSData *match = nil;
        NSUInteger index = 0;
        for (; index < paths.count; index++) {
            @autoreleasepool {
                if (weak.bookmarkRequest != request) break;
                NSData *data = bookmarkSnapshot(paths[index], index < indexed ? prefix : nil);
                if (data && [bookmarkDigest(data) isEqual:bookmark[@"sha256"]]) {
                    match = data;
                    break;
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            ReviewReader *reader = weak;
            if (!reader || reader.bookmarkRequest != request || ![reader.files.array isEqual:paths]) {
                completion(@"the reader changed. select the bookmark again.");
                return;
            }
            if (!match) {
                completion(@"the exact pdf version is unavailable. link the original with the paperclip and try again.");
                return;
            }
            PDFDocument *document = [[PDFDocument alloc] initWithData:match];
            NSUInteger page = [bookmark[@"page"] unsignedIntegerValue];
            if (document.isLocked || page > document.pageCount || ![document pageAtIndex:page - 1]) {
                completion(@"this page is unavailable in the matched pdf.");
                return;
            }
            [reader.picker selectItemAtIndex:index];
            [reader loadSelectionWithVerifiedPDF:document bookmark:bookmark];
            if (reader.onDocument) reader.onDocument();
            if (reader.pdf.document != document) {
                completion(@"the pdf is no longer available.");
                return;
            }
            completion([NSString stringWithFormat:@"opened bookmarked page %lu.", (unsigned long)page]);
        });
    });
}

- (void)pageChanged:(NSNotification *)note {
    if (note) self.bookmarkRequest++;
    if (!self.pdf.document) return;
    self.previousPageButton.enabled = self.pdf.canGoToPreviousPage;
    self.nextPageButton.enabled = self.pdf.canGoToNextPage;
    NSUInteger page = self.pdf.currentPage ? [self.pdf.document indexForPage:self.pdf.currentPage] : 0;
    self.page.integerValue = page + 1;
    self.total.stringValue = [NSString stringWithFormat:@"of %lu", (unsigned long)self.pdf.document.pageCount];
}

- (void)movePage:(NSButton *)sender {
    self.bookmarkRequest++;
    if (sender == self.nextPageButton) [self.pdf goToNextPage:sender];
    else [self.pdf goToPreviousPage:sender];
}

- (void)goToPage:(id)sender {
    [self showPage:self.page.integerValue];
}

- (void)showPage:(NSUInteger)number {
    self.bookmarkRequest++;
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
    self.bookmarkRequest++;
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
