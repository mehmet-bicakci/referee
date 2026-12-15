#import <Cocoa/Cocoa.h>
#import "workspace.h"
#import "drafts.h"
#import "kept.h"

// This edition accepts only archives initialized by its setup script.
// Python code is bundled with the app and never loaded from review folders.
static NSString *bundledHelper(NSString *file) {
    NSURL *helpers = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"helpers"];
    return [helpers URLByAppendingPathComponent:file].path;
}

static NSURL *archiveAt(NSURL *candidate) {
    if (!candidate.isFileURL) return nil;
    NSFileManager *files = NSFileManager.defaultManager;
    if (![[files attributesOfItemAtPath:candidate.path error:nil].fileType isEqual:NSFileTypeDirectory]) return nil;
    NSURL *source = candidate;
    for (NSString *component in @[@"index tools", @"source"]) {
        source = [source URLByAppendingPathComponent:component isDirectory:YES];
        if (![[files attributesOfItemAtPath:source.path error:nil].fileType isEqual:NSFileTypeDirectory]) return nil;
    }
    NSString *marker = [candidate URLByAppendingPathComponent:@"index tools/referee-3.txt"].path;
    NSString *workbook = [source URLByAppendingPathComponent:@"reviewer_helper.html"].path;
    for (NSString *path in @[marker, workbook]) {
        if (![[files attributesOfItemAtPath:path error:nil].fileType isEqual:NSFileTypeRegular] ||
            ![files isReadableFileAtPath:path]) return nil;
    }
    if (![[files contentsAtPath:marker] isEqualToData:[@"referee-public-3\n" dataUsingEncoding:NSUTF8StringEncoding]]) return nil;
    return candidate;
}

static NSURL *archiveURL(void) {
    return archiveAt(NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent);
}

static NSDictionary *readObject(NSURL *root, NSString *name) {
    NSData *data = [NSData dataWithContentsOfURL:[root URLByAppendingPathComponent:name]];
    if (!data) return nil;
    NSObject *object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [object isKindOfClass:NSDictionary.class] ? (NSDictionary *)object : nil;
}

static BOOL matchesNumber(id value) {
    return [value isKindOfClass:NSNumber.class] && [value longLongValue] >= 0;
}

static NSDictionary *readSnapshot(NSURL *root) {
    NSDictionary *status = readObject(root, @"index tools/peer-review-status.json");
    NSDictionary *calendar = readObject(root, @"index tools/peer-review-calendar.json");
    if (![status[@"version"] isEqual:@2] || ![calendar[@"version"] isEqual:@1]) return nil;
    NSString *revision = status[@"source_revision"];
    if (![revision isKindOfClass:NSString.class] || !revision.length ||
        ![revision isEqual:calendar[@"source_revision"]]) return nil;
    NSDictionary *summary = status[@"summary"], *workflow = status[@"workflow"];
    if (![summary isKindOfClass:NSDictionary.class] ||
        ![workflow isKindOfClass:NSDictionary.class]) return nil;
    NSArray *dated = calendar[@"open_reviews"], *undated = calendar[@"undated_open_reviews"];
    if (![dated isKindOfClass:NSArray.class] || ![undated isKindOfClass:NSArray.class] ||
        !matchesNumber(summary[@"records"]) || !matchesNumber(workflow[@"completed"]) ||
        !matchesNumber(workflow[@"open"]) || !matchesNumber(workflow[@"needs_confirmation"])) return nil;
    if ([workflow[@"open"] unsignedLongLongValue] != dated.count + undated.count ||
        [summary[@"records"] unsignedLongLongValue] != [workflow[@"open"] unsignedLongLongValue] +
            [workflow[@"completed"] unsignedLongLongValue] + [workflow[@"needs_confirmation"] unsignedLongLongValue]) return nil;

    NSDateFormatter *date = [[NSDateFormatter alloc] init];
    date.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    date.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    date.dateFormat = @"yyyy-MM-dd";
    NSDate *next = nil;
    for (id row in dated) {
        if (![row isKindOfClass:NSDictionary.class]) return nil;
        NSString *value = row[@"due_date"];
        if (![value isKindOfClass:NSString.class]) return nil;
        NSDate *due = [date dateFromString:value];
        if (!due || ![[date stringFromDate:due] isEqual:value]) return nil;
        if (!next || [due compare:next] == NSOrderedAscending) next = due;
    }
    date.locale = NSLocale.currentLocale;
    [date setLocalizedDateFormatFromTemplate:@"yMMMd"];
    NSString *nextDate = next ? [date stringFromDate:next] : @"";
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    NSString *generated = calendar[@"generated_at"];
    NSDate *time = [generated isKindOfClass:NSString.class] ? [iso dateFromString:generated] : nil;
    if (!time) return nil;
    date.timeZone = NSTimeZone.localTimeZone;
    [date setLocalizedDateFormatFromTemplate:@"MMMdjm"];
    return @{@"revision": revision, @"open": workflow[@"open"], @"completed": workflow[@"completed"],
             @"toConfirm": workflow[@"needs_confirmation"], @"undated": @(undated.count),
             @"due": nextDate, @"asOf": [date stringFromDate:time]};
}

static int runCommand(NSURL *root, NSString *binary, NSArray *arguments) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:binary];
    task.currentDirectoryURL = root;
    task.arguments = arguments;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:NULL]) return -1;
    [task waitUntilExit];
    return task.terminationStatus;
}

static NSString *stringValue(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSString *reviewTitle(NSDictionary *row) {
    NSString *title = stringValue(row[@"title"]);
    if (title.length) return title;
    NSString *identifier = stringValue(row[@"id"]);
    return identifier.length ? identifier : row[@"workflow"][@"review_key"];
}

// Query only the dashboard metadata. Never open a manuscript, draft or attachment for search.
static NSString *reviewSearchText(NSDictionary *row) {
    NSString *year = [row[@"year"] isKindOfClass:NSNumber.class] ? [row[@"year"] stringValue] : stringValue(row[@"year"]);
    return [@[stringValue(row[@"title"]),stringValue(row[@"id"]),stringValue(row[@"venue"]),year]
            componentsJoinedByString:@" "];
}

static BOOL matchesSearch(NSDictionary *row, NSArray<NSString *> *terms) {
    if (!terms.count) return YES;
    NSString *text = reviewSearchText(row);
    for (NSString *term in terms) {
        if ([text rangeOfString:term options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch].location == NSNotFound)
            return NO;
    }
    return YES;
}

// Only follow the two addresses emitted by the builder. Keep the original URL spelling for browser storage.
static NSURL *workbookURL(NSURL *root, NSString *path, NSString *key) {
    NSString *canonical = @"index%20tools/source/reviewer_helper.html";
    if (![path isEqual:canonical] && ![path isEqual:@"Index%20Tools/Source/reviewer_helper.html"]) return nil;
    if (key.length != 27 || [key rangeOfString:@"^pr-[a-f0-9]{24}$" options:NSRegularExpressionSearch].location != 0) return nil;
    NSURL *base = [NSURL fileURLWithPath:root.path isDirectory:YES];
    NSURL *url = [NSURL URLWithString:path relativeToURL:base].absoluteURL;
    NSURL *expected = [NSURL URLWithString:canonical relativeToURL:base].absoluteURL;
    id actualID = nil, expectedID = nil;
    if (![url getResourceValue:&actualID forKey:NSURLFileResourceIdentifierKey error:nil] ||
        ![expected getResourceValue:&expectedID forKey:NSURLFileResourceIdentifierKey error:nil] ||
        ![actualID isEqual:expectedID]) return nil;
    return [NSURL URLWithString:[@"#" stringByAppendingString:key] relativeToURL:url].absoluteURL;
}

static NSDictionary *readIndex(NSURL *root, NSDictionary *snapshot) {
    if (!snapshot) return nil;
    NSURL *file = [root URLByAppendingPathComponent:@"peer-review-index.html"];
    NSString *html = [NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:nil];
    NSRange start = [html rangeOfString:@"<script type=\"application/json\" id=\"index-data\">"];
    if (!html || start.location == NSNotFound) return nil;
    NSUInteger offset = NSMaxRange(start);
    NSRange end = [html rangeOfString:@"</script>" options:0 range:NSMakeRange(offset, html.length-offset)];
    if (end.location == NSNotFound) return nil;
    NSString *json = [html substringWithRange:NSMakeRange(offset, end.location-offset)];
    NSDictionary *index = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![index isKindOfClass:NSDictionary.class] || ![snapshot[@"revision"] isEqual:index[@"revision"]] ||
        ![index[@"rows"] isKindOfClass:NSArray.class]) return nil;
    NSString *workflowPath = @"index tools/review workflow.json";
    NSDictionary *canonical = readObject(root,workflowPath);
    id controls = canonical[@"records"];
    if ((controls && ![controls isKindOfClass:NSDictionary.class]) ||
        (!controls && [NSFileManager.defaultManager fileExistsAtPath:[root URLByAppendingPathComponent:workflowPath].path])) return nil;
    NSMutableArray *nativeRows = [NSMutableArray array];
    NSMutableSet *keys = [NSMutableSet set];
    NSCountedSet *states = [NSCountedSet set];
    for (NSDictionary *row in index[@"rows"]) {
        if (![row isKindOfClass:NSDictionary.class] || ![row[@"workflow"] isKindOfClass:NSDictionary.class]) return nil;
        NSDictionary *work = row[@"workflow"];
        NSString *key = stringValue(work[@"review_key"]);
        if (key.length != 27 || [key rangeOfString:@"^pr-[a-f0-9]{24}$" options:NSRegularExpressionSearch].location != 0 ||
            [keys containsObject:key] || !ReviewDraftKey(work) ||
            ![@[@"open",@"completed",@"needs_confirmation"] containsObject:stringValue(work[@"state"])]) return nil;
        [keys addObject:key];
        [states addObject:work[@"state"]];
        id control = [row[@"key"] isKindOfClass:NSString.class] ? controls[row[@"key"]] : nil;
        if (control && ![control isKindOfClass:NSDictionary.class]) return nil;
        id rounds = control[@"native_rounds"];
        if (rounds && ![rounds isKindOfClass:NSArray.class]) return nil;
        if ([rounds count]) {
            if (![control[@"state"] isEqual:work[@"state"]] ||
                ![(control[@"updated_at"] ?: NSNull.null) isEqual:(work[@"updated_at"] ?: NSNull.null)]) return nil;
            NSMutableDictionary *native = [work mutableCopy];
            native[@"native_rounds"] = rounds;
            if (!ReviewDraftKey(native)) return nil;
            NSMutableDictionary *decorated = [row mutableCopy];
            decorated[@"workflow"] = native;
            [nativeRows addObject:decorated];
        } else [nativeRows addObject:row];
    }
    if ([states countForObject:@"open"] != [snapshot[@"open"] unsignedIntegerValue] ||
        [states countForObject:@"completed"] != [snapshot[@"completed"] unsignedIntegerValue] ||
        [states countForObject:@"needs_confirmation"] != [snapshot[@"toConfirm"] unsignedIntegerValue]) return nil;
    NSMutableDictionary *nativeIndex = [index mutableCopy];
    nativeIndex[@"rows"] = nativeRows;
    return nativeIndex;
}

static NSString *dueLabel(NSDictionary *work) {
    NSString *due = stringValue(work[@"due_date"]);
    if ([work[@"state"] isEqual:@"completed"]) return @"completed";
    if (!due.length) return @"deadline unknown";
    NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = [NSTimeZone timeZoneWithName:stringValue(work[@"timezone"])] ?: NSTimeZone.localTimeZone;
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = calendar.timeZone;
    formatter.dateFormat = @"yyyy-MM-dd";
    NSDate *date = [formatter dateFromString:due];
    if (!date) return @"check deadline";
    NSInteger days = [calendar components:NSCalendarUnitDay fromDate:[calendar startOfDayForDate:NSDate.date] toDate:date options:0].day;
    NSString *relative = days == 0 ? @"today" : days == 1 ? @"tomorrow" :
        [NSString stringWithFormat:@"%ld day%@ %@", (long)labs(days), labs(days) == 1 ? @"" : @"s", days < 0 ? @"overdue" : @"left"];
    formatter.locale = NSLocale.currentLocale;
    [formatter setLocalizedDateFormatFromTemplate:@"yMMMd"];
    NSString *time = stringValue(work[@"deadline_time"]);
    NSString *cutoff = time.length ? [NSString stringWithFormat:@" · %@ %@",time,work[@"timezone"]] : @"";
    return [NSString stringWithFormat:@"%@ · %@%@",relative,[formatter stringFromDate:date],cutoff];
}

static NSString *pythonPath(NSURL *root) {
    for (NSString *python in @[@"/usr/local/bin/python3", @"/opt/homebrew/bin/python3", @"/usr/bin/python3"]) {
        if (![NSFileManager.defaultManager isExecutableFileAtPath:python]) continue;
        if (runCommand(root, python, @[@"-I", @"-B", @"-c", @"import sys; sys.exit(sys.version_info < (3, 9))"]) == 0) return python;
    }
    return nil;
}

static NSDictionary *decision(NSURL *root, NSArray *args, NSString *version, int *status) {
    *status = -1;
    NSString *python = pythonPath(root);
    if (!python) return nil;
    NSMutableArray *arguments = [@[@"-I", @"-B", bundledHelper(@"manage_reviews.py"), @"--root",root.path] mutableCopy];
    if (version) [arguments addObject:@"--apply"];
    [arguments addObject:@"set-review"];
    [arguments addObjectsFromArray:args];
    if (version) [arguments addObjectsFromArray:@[@"--expected-version",version]];
    NSTask *task = [[NSTask alloc] init];
    task.currentDirectoryURL = root;
    task.executableURL = [NSURL fileURLWithPath:python];
    task.arguments = arguments;
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil]) return nil;
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    *status = task.terminationStatus;
    if (*status || !data.length) return nil;
    id result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [result isKindOfClass:NSDictionary.class] ? result : nil;
}

static NSString *rebuildArchive(NSURL *root) {
    NSString *source = bundledHelper(@"build_index.py");
    if (![NSFileManager.defaultManager isReadableFileAtPath:source]) {
        return @"could not read the updater. check archive access and whether its files are downloaded.";
    }
    NSString *python = pythonPath(root);
    if (python) {
        return runCommand(root, python, @[@"-I", @"-B", source, @"--root", root.path]) == 0 ? nil :
            @"the rebuild failed. check archive access and the updater logs.";
    }
    return @"python 3.9 or newer is required to rebuild the index.";
}

static NSTextField *label(NSString *text, CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *view = [NSTextField labelWithString:text];
    view.font = [NSFont systemFontOfSize:size weight:weight];
    view.textColor = color;
    return view;
}

static NSStackView *vertical(NSArray<NSView *> *views, CGFloat spacing) {
    NSStackView *stack = [NSStackView stackViewWithViews:views];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = spacing;
    return stack;
}

@interface PeerReview : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuItemValidation>
@property NSDictionary *indexData;
@property NSArray *rows;
@property NSSegmentedControl *filter;
@property NSSearchField *search;
@property NSTextField *resultCount;
@property NSTextField *emptyList;
@property NSTableView *table;
@property NSButton *resumeButton;
@property NSButton *reconnectArchiveButton;
@property NSURL *scopedArchiveAccess;
@property BOOL attemptedArchiveReconnect;
@property NSButton *browserButton;
@property ReviewAssistant *assistant;
@property NSMutableDictionary<NSString *,ReviewWorkspace *> *workspaces;
@property NSMutableDictionary<NSString *,NSString *> *openingWorkspaces;
@property NSButton *editButton;
@property NSButton *submitButton;
@property NSWindow *window;
@property NSURL *root;
@property NSTextField *openCount;
@property NSTextField *completedCount;
@property NSTextField *confirmCount;
@property NSTextField *deadline;
@property NSTextField *updated;
@property NSTextField *feedback;
@property NSButton *refreshButton;
@property NSTimer *timer;
@property NSButton *inboxButton;
@property NSArray<NSDictionary *> *inboxPending;
@property BOOL inboxBusy;
@property BOOL snapshotReady;
@end

@implementation PeerReview
- (NSButton *)button:(NSString *)title icon:(NSString *)icon action:(SEL)action {
    NSButton *button = [NSButton buttonWithTitle:title target:self action:action];
    button.image = [NSImage imageWithSystemSymbolName:icon accessibilityDescription:nil];
    button.imagePosition = NSImageLeading;
    return button;
}

- (NSStackView *)metric:(NSTextField **)value caption:(NSString *)caption {
    *value = label(@"—", 29, NSFontWeightSemibold, NSColor.labelColor);
    (*value).font = [NSFont monospacedDigitSystemFontOfSize:29 weight:NSFontWeightSemibold];
    NSStackView *view = vertical(@[*value, label(caption, 12, NSFontWeightMedium, NSColor.secondaryLabelColor)], 3);
    [[view.widthAnchor constraintGreaterThanOrEqualToConstant:115] setActive:YES];
    return view;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.root = archiveURL();
    NSMenu *bar = [[NSMenu alloc] init];
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [bar addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"referee"];
    [appMenu addItemWithTitle:@"local diagnostics…" action:@selector(diagnostics:) keyEquivalent:@""].target = self;
    [appMenu addItem:NSMenuItem.separatorItem];
    [appMenu addItemWithTitle:@"quit referee" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    NSApp.mainMenu = bar;

    NSMenuItem *editItem = [bar addItemWithTitle:@"edit" action:nil keyEquivalent:@""];
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"edit"];
    editItem.submenu = edit;
    [edit addItemWithTitle:@"undo" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItemWithTitle:@"cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"select all" action:@selector(selectAll:) keyEquivalent:@"a"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"find reviews" action:@selector(findReviews:) keyEquivalent:@"f"].target = self;
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 600)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
          backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"referee";
    self.window.releasedWhenClosed = NO;
    if (self.root) [self configureDashboard];
    else [self configureSetup];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)configureSetup {
    [self.window setContentSize:NSMakeSize(530, 320)];
    [self.window setContentMinSize:NSMakeSize(530, 320)];
    [self.window center];
    NSTextField *instructions = [NSTextField wrappingLabelWithString:
        @"Choose a Referee 3 folder created with macos/setup.sh, or quit and open the app inside that folder."];
    NSTextField *notice = [NSTextField wrappingLabelWithString:
        @"Open only an archive you trust. Referee may file matching documents from its inbox using the tools bundled with this app."];
    notice.textColor = NSColor.secondaryLabelColor;
    self.feedback = [NSTextField wrappingLabelWithString:@""];
    self.feedback.textColor = NSColor.systemOrangeColor;
    NSButton *choose = [self button:@"choose trusted archive…" icon:@"folder" action:@selector(chooseArchive:)];
    NSStackView *actions = [NSStackView stackViewWithViews:@[choose,
        [self button:@"local diagnostics…" icon:@"stethoscope" action:@selector(diagnostics:)]]];
    NSStackView *body = vertical(@[label(@"open a review archive", 24, NSFontWeightSemibold, NSColor.labelColor),
        instructions, notice, actions, self.feedback], 16);
    body.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = self.window.contentView;
    [content addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
        [body.widthAnchor constraintEqualToConstant:466],
        [body.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [body.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [instructions.widthAnchor constraintEqualToAnchor:body.widthAnchor],
        [notice.widthAnchor constraintEqualToAnchor:body.widthAnchor],
        [self.feedback.widthAnchor constraintEqualToAnchor:body.widthAnchor]
    ]];
}

- (void)chooseArchive:(id)sender {
    if (self.root) return;
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.canCreateDirectories = NO;
    panel.allowsMultipleSelection = NO;
    panel.message = @"Choose a trusted Referee 3 archive. The app may file matching inbox documents.";
    panel.prompt = @"Trust and open";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK) [self openChosenArchive:panel.URL];
    }];
}

- (void)openChosenArchive:(NSURL *)chosen {
    if (self.root || !chosen.isFileURL) return;
    BOOL scoped = [chosen startAccessingSecurityScopedResource];
    self.root = archiveAt(chosen);
    if (!self.root) {
        if (scoped) [chosen stopAccessingSecurityScopedResource];
        self.feedback.stringValue = @"could not open the archive. choose the folder created by Referee 3 setup and check access to its files.";
        return;
    }
    if (scoped) self.scopedArchiveAccess = chosen;
    self.window.contentView = [[NSView alloc] initWithFrame:self.window.contentView.bounds];
    [self.window setContentSize:NSMakeSize(760, 600)];
    [self configureDashboard];
}

- (void)configureDashboard {
    self.assistant = [ReviewAssistant new];
    self.workspaces = [NSMutableDictionary dictionary];
    self.openingWorkspaces = [NSMutableDictionary dictionary];
    [self.window setContentMinSize:NSMakeSize(710, 520)];
    [self.window center];

    NSTextField *open = nil, *completed = nil, *confirm = nil;
    NSStackView *openMetric = [self metric:&open caption:@"open"];
    NSStackView *completedMetric = [self metric:&completed caption:@"completed"];
    NSStackView *confirmMetric = [self metric:&confirm caption:@"to confirm"];
    self.openCount = open;
    self.completedCount = completed;
    self.confirmCount = confirm;
    NSStackView *metrics = [NSStackView stackViewWithViews:@[openMetric, confirmMetric, completedMetric]];
    metrics.spacing = 22;
    self.deadline = label(@"", 14, NSFontWeightSemibold, NSColor.labelColor);
    self.updated = label(@"", 11, NSFontWeightRegular, NSColor.secondaryLabelColor);
    NSTextField *heading = label(@"referee", 27, NSFontWeightSemibold, NSColor.labelColor);
    NSStackView *status = vertical(@[self.deadline,self.updated],5);
    [metrics addArrangedSubview:status];
    self.filter = [NSSegmentedControl segmentedControlWithLabels:@[@"open",@"to confirm",@"completed",@"all"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(showRows)];
    self.filter.selectedSegment = 0;
    self.filter.accessibilityLabel = @"review status";
    self.search = [[NSSearchField alloc] initWithFrame:NSZeroRect];
    self.search.placeholderString = @"title, id, venue or year";
    self.search.accessibilityLabel = @"find reviews by title, id, venue or year";
    self.search.toolTip = @"search the selected status · ⌘F · press ↓ to select a result";
    self.search.delegate = self;
    self.search.maximumRecents = 0;
    [self.search setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self.search setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.resultCount = label(@"",12,NSFontWeightMedium,NSColor.secondaryLabelColor);
    self.resultCount.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
    self.resultCount.toolTip = @"matching reviews in the selected status";
    self.table = [[NSTableView alloc] init];
    self.table.headerView = nil;
    self.table.rowHeight = 62;
    self.table.style = NSTableViewStyleInset;
    self.table.delegate = self;
    self.table.dataSource = self;
    self.table.target = self;
    self.table.doubleAction = @selector(resume:);
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"review"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    [self.table addTableColumn:column];
    self.table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    NSScrollView *scroll = [[NSScrollView alloc] init];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.documentView = self.table;
    self.emptyList = label(@"",14,NSFontWeightMedium,NSColor.secondaryLabelColor);
    self.emptyList.hidden = YES;
    self.emptyList.translatesAutoresizingMaskIntoConstraints = NO;
    self.resumeButton = [self button:@"continue reviewing" icon:@"doc.text" action:@selector(resume:)];
    self.browserButton = [self button:@"browser workbook" icon:@"safari" action:@selector(browser:)];
    self.resumeButton.keyEquivalent = @"\r";
    self.editButton = [self button:@"change deadline…" icon:@"calendar" action:@selector(edit:)];
    self.submitButton = [self button:@"record submission…" icon:@"checkmark.circle" action:@selector(edit:)];
    self.reconnectArchiveButton=[self button:@"reconnect archive…" icon:@"folder.badge.questionmark" action:@selector(reconnectArchive:)];
    self.reconnectArchiveButton.hidden=YES;
    NSStackView *controls = [NSStackView stackViewWithViews:@[self.resumeButton,self.editButton,self.submitButton]];
    self.refreshButton = [self button:@"refresh" icon:@"arrow.clockwise" action:@selector(refresh:)];
    self.inboxButton=[self button:@"inbox" icon:@"tray.and.arrow.down" action:@selector(inbox:)];
    self.inboxPending=@[];
    NSStackView *tools = [NSStackView stackViewWithViews:@[self.inboxButton,self.refreshButton,
        [self button:@"ai settings" icon:@"slider.horizontal.3" action:@selector(aiSettings:)],self.reconnectArchiveButton,
        [self button:@"more…" icon:@"ellipsis.circle" action:@selector(moreTools:)]]];
    self.feedback = [NSTextField wrappingLabelWithString:@""];
    self.feedback.textColor = NSColor.secondaryLabelColor;
    NSStackView *toolbar = [NSStackView stackViewWithViews:@[self.filter,self.search,self.resultCount]];
    toolbar.spacing = 12;
    NSStackView *body = vertical(@[heading,metrics,toolbar,scroll,controls,self.feedback,tools],15);
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [self.window.contentView addSubview:body];
    [self.window.contentView addSubview:self.emptyList];
    [NSLayoutConstraint activateConstraints:@[
        [body.leadingAnchor constraintEqualToAnchor:self.window.contentView.leadingAnchor constant:26],
        [body.topAnchor constraintEqualToAnchor:self.window.contentView.topAnchor constant:22],
        [body.trailingAnchor constraintEqualToAnchor:self.window.contentView.trailingAnchor constant:-26],
        [body.bottomAnchor constraintEqualToAnchor:self.window.contentView.bottomAnchor constant:-22],
        [toolbar.widthAnchor constraintEqualToAnchor:body.widthAnchor],
        [self.search.widthAnchor constraintGreaterThanOrEqualToConstant:150],
        [self.emptyList.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
        [self.emptyList.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
        [scroll.widthAnchor constraintEqualToAnchor:body.widthAnchor],
        [scroll.heightAnchor constraintGreaterThanOrEqualToConstant:135],
        [self.feedback.widthAnchor constraintEqualToAnchor:body.widthAnchor],
        [self.feedback.heightAnchor constraintEqualToConstant:34]
    ]];
    [self.table sizeLastColumnToFit];

    [self reload];
    [self runIntake:@"auto" arguments:@[]];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:15 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
}

- (NSDictionary *)selected {
    NSInteger number = self.table.selectedRow;
    return number >= 0 && number < (NSInteger)self.rows.count ? self.rows[number] : nil;
}

- (void)updateControls {
    // The all-status view can mix open assignments, invitations and completed reviews.
    NSString *state = self.selected[@"workflow"][@"state"];
    BOOL enabled = state.length && self.refreshButton.enabled;
    self.resumeButton.enabled = enabled;
    self.browserButton.enabled = enabled;
    self.editButton.enabled = enabled;
    self.submitButton.enabled = enabled && ![state isEqual:@"completed"];
    self.submitButton.hidden = [state isEqual:@"completed"] || (!state && self.filter.selectedSegment == 2);
    self.editButton.title = [state isEqual:@"completed"] ? @"reopen round…" :
        [state isEqual:@"needs_confirmation"] ? @"mark open…" : [state isEqual:@"open"] ? @"change deadline…" : @"edit review…";
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return item.action != @selector(findReviews:) || (self.search && self.window.isKeyWindow);
}

- (void)findReviews:(id)sender {
    if (self.window.isKeyWindow) [self.search selectText:sender];
}

- (void)controlTextDidChange:(NSNotification *)note {
    if (note.object == self.search) [self showRows];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (control != self.search || view.hasMarkedText) return NO;
    if (command != @selector(insertNewline:) && command != @selector(moveDown:)) return NO;
    // Pressing return while typing focuses the results, never a review or a status action.
    if (self.rows.count) {
        if (!self.selected) [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [self.table scrollRowToVisible:self.table.selectedRow];
        [self.window makeFirstResponder:self.table];
    }
    return YES;
}

- (void)tableViewSelectionDidChange:(NSNotification *)note { [self updateControls]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return self.rows.count; }

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)number {
    NSDictionary *row = self.rows[number];
    NSString *title = reviewTitle(row);
    NSTextField *name = label(title,14,NSFontWeightMedium,NSColor.labelColor);
    name.lineBreakMode = NSLineBreakByTruncatingTail;
    name.toolTip = title;
    NSMutableArray *details = [NSMutableArray array];
    NSString *state = row[@"workflow"][@"state"];
    if (self.filter.selectedSegment == 3 && ![state isEqual:@"completed"])
        [details addObject:[state isEqual:@"open"] ? @"open" : @"to confirm"];
    [details addObject:dueLabel(row[@"workflow"])];
    if (stringValue(row[@"id"]).length) [details addObject:row[@"id"]];
    if (stringValue(row[@"venue"]).length) [details addObject:row[@"venue"]];
    if ([row[@"year"] isKindOfClass:NSNumber.class]) [details addObject:[row[@"year"] stringValue]];
    NSTextField *subtitle = label([details componentsJoinedByString:@"  ·  "],12,NSFontWeightRegular,NSColor.secondaryLabelColor);
    subtitle.lineBreakMode = NSLineBreakByTruncatingTail;
    subtitle.toolTip = subtitle.stringValue;
    NSStackView *cell = vertical(@[name,subtitle],5);
    cell.edgeInsets = NSEdgeInsetsMake(10,8,10,8);
    for (NSTextField *field in @[name,subtitle]) {
        [field setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [field.widthAnchor constraintEqualToAnchor:cell.widthAnchor constant:-16].active = YES;
    }
    return cell;
}

- (void)showRows {
    NSString *selectedKey = self.selected[@"workflow"][@"review_key"];
    NSInteger scope = self.filter.selectedSegment;
    if (scope < 0 || scope > 3) return;
    NSString *state = @[@"open",@"needs_confirmation",@"completed",@"all"][scope];
    NSMutableArray *terms = [NSMutableArray array];
    for (NSString *term in [self.search.stringValue componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet])
        if (term.length) [terms addObject:term];
    NSMutableArray *rows = [NSMutableArray array];
    NSUInteger total = 0;
    for (NSDictionary *row in self.indexData[@"rows"]) {
        if (scope != 3 && ![row[@"workflow"][@"state"] isEqual:state]) continue;
        total++;
        if (matchesSearch(row,terms)) [rows addObject:row];
    }
    if (scope == 0 || scope == 3) {
        NSDictionary *priority = @{@"open":@0,@"needs_confirmation":@1,@"completed":@2};
        [rows sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSString *aState = a[@"workflow"][@"state"], *bState = b[@"workflow"][@"state"];
            if (![aState isEqual:bState]) return [priority[aState] compare:priority[bState]];
            if (![aState isEqual:@"open"]) return NSOrderedSame;
            NSString *left = stringValue(a[@"workflow"][@"due_date"]);
            NSString *right = stringValue(b[@"workflow"][@"due_date"]);
            return [(left.length ? left : @"9999-12-31") compare:(right.length ? right : @"9999-12-31")];
        }];
    }
    [self.table deselectAll:nil];
    self.rows = rows;
    [self.table reloadData];
    if (rows.count) {
        NSUInteger index = [rows indexOfObjectPassingTest:^BOOL(NSDictionary *row, NSUInteger idx, BOOL *stop) {
            return [row[@"workflow"][@"review_key"] isEqual:selectedKey];
        }];
        // A filtered-out review must never silently become another review under an active search.
        if (index == NSNotFound && !terms.count && scope != 3) index = 0;
        if (index != NSNotFound) [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
        [self.table scrollRowToVisible:index == NSNotFound ? 0 : (NSInteger)index];
    }
    self.resultCount.stringValue = !self.indexData ? @"—" : terms.count ?
        [NSString stringWithFormat:@"%lu of %lu",(unsigned long)rows.count,(unsigned long)total] :
        [NSString stringWithFormat:@"%lu review%@",(unsigned long)total,total == 1 ? @"" : @"s"];
    self.emptyList.stringValue = !self.indexData ? @"review list unavailable · refresh the index" :
        terms.count ? (scope == 3 ? @"no matches · try fewer words" : @"no matches · try all statuses or fewer words") :
        @[@"no open reviews",@"no reviews awaiting confirmation",@"no completed reviews",@"no reviews yet · start from inbox"][scope];
    self.emptyList.hidden = rows.count > 0;
    [self updateControls];
}

- (void)aiSettings:(id)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"ai settings"];
    NSMenuItem *status = [menu addItemWithTitle:[@"active · " stringByAppendingString:self.assistant.providerLabel] action:nil keyEquivalent:@""];
    status.enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    for (NSArray *option in @[@[@"Continue with ChatGPT",@"plan"],
                              @[@"api settings",@"api"], @[@"turn off ai",@"off"], @[@"sign out of chatgpt",@"signout"]]) {
        NSMenuItem *item = [menu addItemWithTitle:option[0] action:@selector(selectAI:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = option[1];
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,0) inView:sender];
}

- (void)selectAI:(NSMenuItem *)item {
    self.feedback.stringValue = [item.representedObject isEqual:@"plan"] ? @"complete sign-in in your browser or choose a saved account…" : @"checking connection…";
    [self.assistant connect:item.representedObject window:self.window completion:^(NSString *message) {
        self.feedback.stringValue = message.length ? message : [@"active · " stringByAppendingString:self.assistant.providerLabel];
    }];
}

- (void)resume:(id)sender {
    if (!self.resumeButton.enabled || !self.selected) return;
    [self openWorkspaceForRow:self.selected];
}

- (void)keptMenu:(id)sender {
    NSMenu *menu=[[NSMenu alloc] initWithTitle:@"kept pdfs"];
    NSArray *rows=[ReviewKeptPDFs savedRowsForArchive:self.root];
    for(NSDictionary *row in [rows sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b) {
        return [reviewTitle(a) localizedCaseInsensitiveCompare:reviewTitle(b)];
    }]){
        NSString *title=reviewTitle(row);
        NSString *identifier=stringValue(row[@"id"]);
        if(identifier.length && ![title isEqual:identifier])title=[NSString stringWithFormat:@"%@ · %@",title,identifier];
        NSMenuItem *item=[menu addItemWithTitle:title action:@selector(openKeptWorkspace:) keyEquivalent:@""];
        item.target=self;
        item.representedObject=row;
    }
    if(!menu.numberOfItems){
        self.feedback.stringValue=@"no private copies yet. open a review pdf and choose keep a private copy.";
        return;
    }
    NSView *position=[sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : sender;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,0) inView:position];
}

- (void)openKeptWorkspace:(NSMenuItem *)item {
    NSDictionary *saved=item.representedObject;
    NSString *key=saved[@"workflow"][@"review_key"];
    for(NSDictionary *live in self.indexData[@"rows"]){
        if([live[@"workflow"][@"review_key"] isEqual:key]){
            [self openWorkspaceForRow:live];
            return;
        }
    }
    // A copy must remain reachable even when the original was the last indexed file.
    // This builds a native workspace only. It never writes a new archive row or calendar record.
    NSDictionary *config=readObject(self.root,@"index tools/review workflow.json");
    id records=config[@"records"];
    id control=[records isKindOfClass:NSDictionary.class] ? records[saved[@"key"]] : nil;
    NSMutableDictionary *work=[saved[@"workflow"] mutableCopy];
    id rounds=[control isKindOfClass:NSDictionary.class] ? control[@"native_rounds"] : nil;
    if(rounds)work[@"native_rounds"]=rounds;
    if(!ReviewDraftKey(work)) {
        self.feedback.stringValue=@"could not verify the current round for this kept workspace.";
        return;
    }
    NSMutableDictionary *row=[saved mutableCopy];
    row[@"workflow"]=work;
    [self openWorkspaceForRow:row];
}

- (void)reconnectArchive:(id)sender {
    if(self.attemptedArchiveReconnect)return;
    NSOpenPanel *panel=NSOpenPanel.openPanel;
    panel.canChooseDirectories=YES;panel.canChooseFiles=NO;
    panel.allowsMultipleSelection=NO;panel.directoryURL=self.root.URLByDeletingLastPathComponent;
    panel.message=@"Select the existing Referee 3 archive folder. Referee won’t move or replace any files.";
    panel.prompt=@"Reconnect";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result){
        if(result!=NSModalResponseOK)return;
        NSURL *chosen=panel.URL;
        NSString *oldPath=self.root.path.stringByResolvingSymlinksInPath;
        if(![chosen.path.stringByResolvingSymlinksInPath isEqual:oldPath]){
            self.feedback.stringValue=@"select the existing Referee 3 archive folder. No files were moved.";return;
        }
        if([chosen startAccessingSecurityScopedResource]){
            [self.scopedArchiveAccess stopAccessingSecurityScopedResource];
            self.scopedArchiveAccess=chosen;
        }
        self.attemptedArchiveReconnect=YES;
        self.reconnectArchiveButton.hidden=YES;
        [self.openingWorkspaces removeAllObjects];
        NSDictionary *row=self.selected;
        if(row)[self openWorkspaceForRow:row];
    }];
}

- (void)openWorkspaceForRow:(NSDictionary *)row {
    NSString *key = row[@"workflow"][@"review_key"];
    NSString *requestedDraft=ReviewDraftKey(row[@"workflow"]);
    if(!key.length || !requestedDraft.length)return;
    ReviewWorkspace *workspace = self.workspaces[key];
    if (workspace) {
        [workspace showWindow:self];
        if(![workspace.draftKey isEqual:requestedDraft]){
            self.feedback.stringValue = @"close the earlier workspace before opening the current round.";
            return;
        }
        [workspace.window makeKeyAndOrderFront:nil];
        return;
    }
    if(self.openingWorkspaces[key]){
        self.feedback.stringValue=@"still waiting for the local review files. you can keep using the dashboard.";
        return;
    }
    if(self.openingWorkspaces.count>=2){
        self.feedback.stringValue=@"two reviews are waiting for local files. wait for them before opening another.";
        return;
    }
    NSString *token=NSUUID.UUID.UUIDString;
    self.openingWorkspaces[key]=token;
    self.feedback.stringValue=@"checking the saved draft and review round…";
    NSURL *root=self.root;
    __weak PeerReview *weak=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,7*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        PeerReview *owner=weak;
        if(![owner.openingWorkspaces[key] isEqual:token])return;
        owner.reconnectArchiveButton.hidden=owner.attemptedArchiveReconnect;
        owner.feedback.stringValue=owner.attemptedArchiveReconnect?
            @"the selected archive is still waiting on macOS file access. the dashboard stays available.":
            @"macOS is taking too long to open the saved draft. use reconnect archive and select the existing folder.";
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSError *error=nil;
        NSDictionary *prepared=[ReviewWorkspace prepareDraftAtRoot:root row:row error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            PeerReview *owner=weak;
            if(![owner.openingWorkspaces[key] isEqual:token])return;
            [owner.openingWorkspaces removeObjectForKey:key];
            if(!prepared){
                owner.feedback.stringValue=error.localizedDescription ?: @"the saved draft could not be opened.";
                owner.reconnectArchiveButton.hidden=owner.attemptedArchiveReconnect;
                return;
            }
            // Refuse to open an earlier draft if the index changed while storage was loading.
            NSDictionary *indexed=nil;
            for(NSDictionary *candidate in owner.indexData[@"rows"] ?: @[]){
                if([candidate[@"workflow"][@"review_key"] isEqual:key]){indexed=candidate;break;}
            }
            if((indexed && ![ReviewDraftKey(indexed[@"workflow"]) isEqual:requestedDraft]) ||
               (!indexed && ![row[@"keptOnly"] boolValue])){
                owner.feedback.stringValue=@"the review changed or is no longer indexed. refresh and open it again.";
                return;
            }
            ReviewWorkspace *opened=[[ReviewWorkspace alloc] initWithRoot:root row:indexed ?: row assistant:owner.assistant prepared:prepared];
            if(!opened){
                owner.feedback.stringValue=@"the verified workspace could not be opened.";
                return;
            }
            owner.workspaces[key]=opened;
            opened.onClose=^{ [weak.workspaces removeObjectForKey:key]; };
            owner.feedback.stringValue=@"";
            owner.reconnectArchiveButton.hidden=YES;
            [opened showWindow:owner];
            [opened.window makeKeyAndOrderFront:nil];
        });
    });
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    for (ReviewWorkspace *workspace in self.workspaces.allValues) {
        if (workspace.unsaved) {
            [workspace showWindow:self];
            NSAlert *alert = [NSAlert new];
            alert.messageText = @"unsaved edits";
            alert.informativeText = @"save a backup in settings or close this workspace before quitting.";
            [alert runModal];
            return NSTerminateCancel;
        }
    }
    return NSTerminateNow;
}

- (void)browser:(id)sender {
    if (!self.resumeButton.enabled) return;
    if ([self.selected[@"workflow"][@"native_rounds"] count]) {
        NSAlert *prompt = [NSAlert new];
        prompt.messageText = @"open the earlier browser workbook?";
        prompt.informativeText = @"the browser workbook uses the original address and is not separate by round. use the native workspace for this revision.";
        [prompt addButtonWithTitle:@"cancel"];
        [prompt addButtonWithTitle:@"open original workbook"];
        if ([prompt runModal] != NSAlertSecondButtonReturn) return;
    }
    NSURL *url = workbookURL(self.root,self.indexData[@"workbook_url"],self.selected[@"workflow"][@"review_key"]);
    if (!url) {
        self.feedback.stringValue = @"workbook address unavailable. check the index and local files.";
        return;
    }
    // Launch Services drops file URL fragments. Let the browser follow the
    // validated relative link, with a separate local redirect for each key.
    // Safari permits navigation into descendants of the opened file's folder.
    NSString *filename = [NSString stringWithFormat:@".workbook-%@.html",url.fragment];
    NSURL *link = [self.root URLByAppendingPathComponent:filename];
    NSString *destination = [NSString stringWithFormat:@"%@#%@",self.indexData[@"workbook_url"],url.fragment];
    NSString *html = [NSString stringWithFormat:@"<!doctype html><meta charset='utf-8'><meta http-equiv='refresh' content='0;url=%@'><a href='%@'>open workbook</a>",destination,destination];
    if (![html writeToURL:link atomically:YES encoding:NSUTF8StringEncoding error:nil]) {
        self.feedback.stringValue = @"could not write the local workbook link. use open index.";
        return;
    }
    [self openURL:link];
}

- (void)edit:(NSButton *)sender {
    NSDictionary *row = self.selected;
    if (!sender.enabled || !row) return;
    NSDictionary *work = row[@"workflow"];
    BOOL submitting = sender == self.submitButton;
    BOOL reopening = [work[@"state"] isEqual:@"completed"];
    BOOL active = [work[@"state"] isEqual:@"open"];
    ReviewWorkspace *openedWorkspace = self.workspaces[work[@"review_key"]];
    if (reopening && openedWorkspace) {
        [openedWorkspace showWindow:self];
        NSAlert *notice = [NSAlert new];
        notice.messageText = @"close the earlier review workspace first";
        notice.informativeText = @"save any outstanding edits before reopening. the new round will get a separate draft.";
        [notice runModal];
        return;
    }
    NSAlert *prompt = [[NSAlert alloc] init];
    prompt.messageText = sender.title;
    NSString *hint = submitting ? @"actual submission date (optional). leave blank if unknown. this only records your decision locally." :
        reopening ? @"enter the confirmed deadline. referee will open a fresh native draft and keep your earlier saved reports read-only. the original browser workbook remains separate." :
        active ? @"enter the confirmed deadline. any existing cutoff time is retained." :
        @"enter the confirmed deadline or leave blank if unknown.";
    NSString *identity = reviewTitle(row);
    if (stringValue(row[@"id"]).length && ![identity isEqual:row[@"id"]])
        identity = [NSString stringWithFormat:@"%@ · %@", identity,row[@"id"]];
    prompt.informativeText = [NSString stringWithFormat:@"%@\n\n%@",identity,hint];
    NSTextField *date = [[NSTextField alloc] initWithFrame:NSMakeRect(0,0,290,26)];
    date.placeholderString = @"yyyy-mm-dd";
    if (active && !submitting) date.stringValue = stringValue(work[@"due_date"]);
    prompt.accessoryView = date;
    prompt.window.initialFirstResponder = date;
    [prompt addButtonWithTitle:@"preview"];
    [prompt addButtonWithTitle:@"cancel"];
    NSString *revision = self.indexData[@"revision"];
    if ([prompt runModal] != NSAlertFirstButtonReturn) return;
    NSString *value = [date.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray *args = [@[@"--record",work[@"review_key"],@"--expected-state",work[@"state"],@"--expected-revision",revision] mutableCopy];
    if (submitting || !active) [args addObjectsFromArray:@[@"--state",submitting ? @"completed" : @"open"]];
    if (value.length) [args addObjectsFromArray:@[submitting ? @"--completed-on" : @"--deadline",value]];
    else if (!submitting && (active || reopening)) {
        self.feedback.stringValue = @"enter a confirmed deadline in yyyy-mm-dd format.";
        return;
    }
    NSString *change = submitting ? @"record submission" : active ? @"change deadline" : reopening ? @"reopen round" : @"mark open";
    NSString *summary = [NSString stringWithFormat:@"%@\n\n%@ · %@ %@",identity,change,submitting ? @"submitted" : @"due",value.length ? value : @"unknown"];
    if (!submitting && active && stringValue(work[@"deadline_time"]).length)
        summary = [summary stringByAppendingFormat:@" · %@ %@",work[@"deadline_time"],work[@"timezone"]];
    [self runDecision:args summary:summary version:nil];
}

- (void)runDecision:(NSArray *)args summary:(NSString *)summary version:(NSString *)version {
    self.refreshButton.enabled = NO;
    [self updateControls];
    self.feedback.stringValue = version ? @"saving and rebuilding…" : @"checking the assignment…";
    NSURL *root = self.root;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        int code;
        NSDictionary *result = decision(root,args,version,&code);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.refreshButton.enabled = YES;
            [self reload];
            [self updateControls];
            if (version) {
                BOOL saved = [result[@"result"] isEqual:@"saved, verified and rebuilt"] || [result[@"result"] isEqual:@"already saved"];
                self.feedback.stringValue = saved && self.indexData ? @"saved locally. reload any open index tab." :
                    code == 2 ? @"decision saved. refresh the index to finish the update." :
                    @"could not verify the change. refresh and check the assignment before retrying.";
                return;
            }
            NSString *token = stringValue(result[@"version"]);
            if (![result[@"result"] isEqual:@"preview"] || !token.length) {
                self.feedback.stringValue = @"preview unavailable. check the date (yyyy-mm-dd), refresh and reselect the assignment.";
                return;
            }
            NSAlert *confirm = [[NSAlert alloc] init];
            confirm.messageText = @"save this change?";
            confirm.informativeText = summary;
            [confirm addButtonWithTitle:@"cancel"];
            [confirm addButtonWithTitle:@"save change"];
            if ([confirm runModal] == NSAlertSecondButtonReturn) [self runDecision:args summary:summary version:token];
            else self.feedback.stringValue = @"change cancelled.";
        });
    });
}


- (void)reload {
    NSDictionary *snapshot = readSnapshot(self.root);
    self.snapshotReady = snapshot != nil;
    NSDictionary *index = readIndex(self.root,snapshot);
    if (index && [self.indexData[@"revision"] isEqual:index[@"revision"]]) {
        NSRange visible = [self.table rowsInRect:self.table.visibleRect];
        if (visible.length) [self.table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:visible]
                                              columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    }
    if (!index || ![self.indexData[@"revision"] isEqual:index[@"revision"]]) {
        self.indexData = index;
        [self showRows];
    }
    self.openCount.stringValue = [snapshot[@"open"] stringValue] ?: @"—";
    self.completedCount.stringValue = [snapshot[@"completed"] stringValue] ?: @"—";
    self.confirmCount.stringValue = [snapshot[@"toConfirm"] stringValue] ?: @"—";
    if (!snapshot) {
        self.deadline.stringValue = @"status temporarily unavailable";
        self.updated.stringValue = @"check archive access or reload after the updater finishes";
        return;
    }
    NSString *due = snapshot[@"due"];
    self.deadline.stringValue = due.length ? [@"next due " stringByAppendingString:due] :
        ([snapshot[@"open"] integerValue] ? @"no confirmed deadlines" : @"no open reviews");
    NSUInteger undated = [snapshot[@"undated"] unsignedIntegerValue];
    NSString *status = [@"status as of " stringByAppendingString:snapshot[@"asOf"]];
    self.updated.stringValue = undated ? [NSString stringWithFormat:@"%@  ·  %lu open without a deadline", status, undated] : status;
}

- (void)tick:(NSTimer *)timer { [self reload]; [self runIntake:@"auto" arguments:@[]]; }

// Only report fixed states from the last dashboard load. Never probe AI
// providers, read credentials, enumerate files or interpolate review fields.
- (NSString *)diagnosticSummary {
    NSBundle *bundle = NSBundle.mainBundle;
    NSString *version = stringValue([bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);
    NSString *build = stringValue([bundle objectForInfoDictionaryKey:@"CFBundleVersion"]);
    NSString *status = !self.root ? @"no archive selected" :
        !self.snapshotReady ? @"status and calendar unavailable or inconsistent" :
        !self.indexData ? @"index unavailable or out of sync" : @"status, calendar and index agree";
    return [NSString stringWithFormat:@"referee %@  ·  build %@\n%@\n%@\n\n%@",
        version.length ? version : @"—", build.length ? build : @"—", status,
        !self.root ? @"inbox inactive" : self.inboxBusy ? @"inbox processing" : @"inbox idle",
        !self.root ? @"choose an existing trusted archive to begin." :
        self.indexData ? @"no dashboard repair indicated." :
        @"check folder access and use refresh when the updater finishes."];
}

- (void)diagnostics:(id)sender {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"local diagnostics";
    alert.informativeText = [self.diagnosticSummary stringByAppendingString:
        @"\n\nThis check uses the last dashboard state. It excludes review details and credentials and makes no network requests."];
    [alert addButtonWithTitle:@"done"];
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}

- (void)addMenu:(NSMenu *)menu title:(NSString *)title action:(SEL)action object:(id)object {
    NSMenuItem *item=[menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target=self;
    item.representedObject=object;
}

- (void)moreTools:(id)sender {
    NSMenu *menu=[[NSMenu alloc] initWithTitle:@"more"];
    [self addMenu:menu title:@"stored review files" action:@selector(keptMenu:) object:sender];
    [self addMenu:menu title:@"browser workbook" action:@selector(browser:) object:nil];
    [menu addItem:NSMenuItem.separatorItem];
    [self addMenu:menu title:@"open archive folder" action:@selector(openArchive:) object:nil];
    [self addMenu:menu title:@"open legacy index" action:@selector(openIndex:) object:nil];
    [self addMenu:menu title:@"local diagnostics…" action:@selector(diagnostics:) object:nil];
    [self addMenu:menu title:@"guide" action:@selector(openGuide:) object:nil];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,0) inView:sender];
}

- (void)inbox:(id)sender {
    NSMenu *menu=[[NSMenu alloc] initWithTitle:@"inbox"];
    [self addMenu:menu title:@"open drop folder…" action:@selector(openIntake:) object:nil];
    if(self.inboxPending.count){
        [self addMenu:menu title:@"file existing items" action:@selector(processInbox:) object:nil];
        [menu addItem:NSMenuItem.separatorItem];
    }
    for(NSDictionary *item in self.inboxPending){
        NSString *name=stringValue(item[@"name"]), *why=stringValue(item[@"why"]);
        NSMenuItem *entry=[[NSMenuItem alloc] initWithTitle:name action:nil keyEquivalent:@""];
        NSMenu *choices=[[NSMenu alloc] initWithTitle:name];
        NSMenuItem *reason=[[NSMenuItem alloc] initWithTitle:why action:nil keyEquivalent:@""];
        [choices addItem:reason];
        if(self.selected)
            [self addMenu:choices title:@"file in the selected review" action:@selector(matchInbox:) object:item];
        [self addMenu:choices title:@"create a review from this file…" action:@selector(newInboxReview:) object:item];
        entry.submenu=choices;
        [menu addItem:entry];
    }
    if(!self.inboxPending.count) {
        NSMenuItem *empty=[[NSMenuItem alloc] initWithTitle:@"drop a file to start; referee checks it while open" action:nil keyEquivalent:@""];
        [menu addItem:empty];
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,0) inView:sender];
}

- (void)processInbox:(id)sender { [self runIntake:@"process" arguments:@[]]; }

- (NSPopUpButton *)inboxRolePicker {
    NSPopUpButton *type=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,320,26) pullsDown:NO];
    for(NSArray *pair in @[@[@"detect document type",@""],@[@"manuscript",@"manuscript"],
        @[@"supplement",@"supplement"],@[@"author response",@"author response"],@[@"review report",@"report"],
        @[@"correspondence",@"correspondence"],@[@"other document",@"document"]]){
        [type addItemWithTitle:pair[0]];
        type.lastItem.representedObject=pair[1];
    }
    type.accessibilityLabel=@"document type";
    return type;
}

- (void)matchInbox:(NSMenuItem *)choice {
    NSDictionary *entry=choice.representedObject,*row=self.selected;
    NSString *key=stringValue(row[@"workflow"][@"review_key"]),*file=stringValue(entry[@"token"]);
    if(!key.length||!file.length)return;
    NSAlert *prompt=[NSAlert new];
    prompt.messageText=@"file this document in the selected review?";
    prompt.informativeText=[NSString stringWithFormat:@"%@ → %@. referee will verify the stored bytes before removing it from the drop folder.",entry[@"name"],reviewTitle(row)];
    [prompt addButtonWithTitle:@"cancel"];
    [prompt addButtonWithTitle:@"file document"];
    NSPopUpButton *kind=[self inboxRolePicker];
    prompt.accessoryView=kind;
    if([prompt runModal]==NSAlertSecondButtonReturn){
        NSMutableArray *arguments=[@[[@"--file=" stringByAppendingString:file],[@"--review=" stringByAppendingString:key]] mutableCopy];
        NSString *role=stringValue(kind.selectedItem.representedObject);
        if(role.length)[arguments addObject:[@"--role=" stringByAppendingString:role]];
        [self runIntake:@"attach" arguments:arguments];
    }
}

- (void)newInboxReview:(NSMenuItem *)choice {
    NSDictionary *entry=choice.representedObject;
    NSString *file=stringValue(entry[@"token"]);
    if(!file.length)return;
    NSAlert *prompt=[NSAlert new];
    prompt.messageText=@"name the new review";
    prompt.informativeText=@"the review will appear under to confirm. no deadline or acceptance is assumed.";
    NSTextField *title=[NSTextField textFieldWithString:@""],*venue=[NSTextField textFieldWithString:@""];
    title.placeholderString=@"review title";
    venue.placeholderString=@"journal or venue, if known";
    NSPopUpButton *kind=[self inboxRolePicker];
    NSStackView *fields=vertical(@[title,venue,kind],8);
    fields.frame=NSMakeRect(0,0,350,86);
    [title.widthAnchor constraintEqualToConstant:350].active=YES;
    [venue.widthAnchor constraintEqualToConstant:350].active=YES;
    prompt.accessoryView=fields;
    prompt.window.initialFirstResponder=title;
    [prompt addButtonWithTitle:@"cancel"];
    [prompt addButtonWithTitle:@"create and file"];
    if([prompt runModal]==NSAlertSecondButtonReturn){
        NSMutableArray *arguments=[@[[@"--file=" stringByAppendingString:file],
            [@"--title=" stringByAppendingString:title.stringValue],[@"--venue=" stringByAppendingString:venue.stringValue]] mutableCopy];
        NSString *role=stringValue(kind.selectedItem.representedObject);
        if(role.length)[arguments addObject:[@"--role=" stringByAppendingString:role]];
        [self runIntake:@"new" arguments:arguments];
    }
}

- (void)runIntake:(NSString *)mode arguments:(NSArray *)arguments {
    if(self.inboxBusy){if(![mode isEqual:@"auto"])self.feedback.stringValue=@"the inbox is checking files. try again in a moment.";return;}
    self.inboxBusy=YES;
    NSURL *root=self.root;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSString *python=pythonPath(root);
        NSDictionary *result=nil;
        if(python) {
            NSTask *task=[NSTask new];
            task.currentDirectoryURL=root;
            task.executableURL=[NSURL fileURLWithPath:python];
            task.arguments=[@[@"-I",@"-B",bundledHelper(@"referee_inbox.py"),@"--root",root.path,mode] arrayByAddingObjectsFromArray:arguments];
            NSPipe *pipe=[NSPipe pipe];
            task.standardOutput=pipe;
            task.standardError=NSFileHandle.fileHandleWithNullDevice;
            if([task launchAndReturnError:nil]){
                NSData *json=[pipe.fileHandleForReading readDataToEndOfFile];
                [task waitUntilExit];
                if(task.terminationStatus==0 && json.length)result=[NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
            }
        }
        NSInteger filed=[result[@"filed"] integerValue];
        NSString *failure=filed ? rebuildArchive(root) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            self.inboxBusy=NO;
            BOOL manual=[mode isEqual:@"attach"] || [mode isEqual:@"new"];
            NSString *error=stringValue(result[@"error"]);
            if([result[@"waiting"] isKindOfClass:NSArray.class] && !(manual && error.length))self.inboxPending=result[@"waiting"];
            self.inboxButton.title=self.inboxPending.count ? [NSString stringWithFormat:@"inbox · %lu",(unsigned long)self.inboxPending.count] : @"inbox";
            if(filed){
                [self reload];
                for(NSString *key in result[@"keys"])[self.workspaces[key] refreshManagedFiles];
                self.feedback.stringValue=failure.length ? @"files stored. refresh to update the review list." :
                    [NSString stringWithFormat:@"%ld %@ filed in referee.",(long)filed,filed==1?@"file":@"files"];
            }else if(![mode isEqual:@"auto"]){
                self.feedback.stringValue=error.length ? error : result ? @"nothing matched automatically. choose a review in the inbox." : @"the inbox could not be checked.";
            }
        });
    });
}

- (void)openURL:(NSURL *)url {
    if (![NSFileManager.defaultManager fileExistsAtPath:url.path] || ![NSWorkspace.sharedWorkspace openURL:url]) {
        self.feedback.stringValue = @"could not open this item. check that the archive is available and accessible.";
    }
}

- (void)openIndex:(id)sender { [self openURL:[self.root URLByAppendingPathComponent:@"peer-review-index.html"]]; }
- (void)openIntake:(id)sender { [self openURL:[self.root URLByAppendingPathComponent:@"new reviews" isDirectory:YES]]; }
- (void)openArchive:(id)sender { [self openURL:self.root]; }
- (void)openGuide:(id)sender { [self openURL:[self.root URLByAppendingPathComponent:@"index tools/readme.md"]]; }

- (void)refresh:(id)sender {
    self.refreshButton.enabled = NO;
    [self updateControls];
    self.feedback.stringValue = @"refreshing the index…";
    NSURL *root = self.root;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *failure = rebuildArchive(root);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self reload];
            self.refreshButton.enabled = YES;
            [self updateControls];
            self.feedback.stringValue = failure ?: (self.indexData ?
                @"index refreshed. reload any index tab that is already open." :
                @"the rebuild finished. the dashboard could not verify the status files.");
        });
    });
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)application { return YES; }
- (void)applicationWillTerminate:(NSNotification *)note {
    [self.timer invalidate];
    [self.scopedArchiveAccess stopAccessingSecurityScopedResource];
    self.scopedArchiveAccess = nil;
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 3 && strcmp(argv[1], "--check-archive") == 0) {
            if (!archiveAt([NSURL fileURLWithPath:@(argv[2]) isDirectory:YES])) return 1;
            NSDictionary *snapshot = readSnapshot([NSURL fileURLWithPath:@(argv[2]) isDirectory:YES]);
            NSDictionary *index = readIndex([NSURL fileURLWithPath:@(argv[2]) isDirectory:YES],snapshot);
            if (!index) return 1;
            for (NSDictionary *row in index[@"rows"]) {
                if (!workbookURL([NSURL fileURLWithPath:@(argv[2]) isDirectory:YES],index[@"workbook_url"],row[@"workflow"][@"review_key"])) return 1;
            }
            NSData *data = [NSJSONSerialization dataWithJSONObject:snapshot options:NSJSONWritingSortedKeys error:NULL];
            if (!data) return 1;
            printf("%s\n", [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] UTF8String]);
            return 0;
        }
        NSApplication *application = NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) PeerReview *controller = [[PeerReview alloc] init];
        application.delegate = controller;
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];
        [application run];
    }
    return 0;
}
