#import <Cocoa/Cocoa.h>
#import "workspace.h"

static NSURL *archiveURL(void) {
    return NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent;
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
    NSDictionary *status = readObject(root, @"Index Tools/Peer-Review-Status.json");
    NSDictionary *calendar = readObject(root, @"Index Tools/Peer-Review-Calendar.json");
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
    date.dateFormat = @"d MMM yyyy";
    NSString *nextDate = next ? [date stringFromDate:next].lowercaseString : @"";
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    NSString *generated = calendar[@"generated_at"];
    NSDate *time = [generated isKindOfClass:NSString.class] ? [iso dateFromString:generated] : nil;
    if (!time) return nil;
    date.timeZone = NSTimeZone.localTimeZone;
    date.dateFormat = @"d MMM, HH:mm";
    return @{@"revision": revision, @"open": workflow[@"open"], @"completed": workflow[@"completed"],
             @"toConfirm": workflow[@"needs_confirmation"], @"undated": @(undated.count),
             @"due": nextDate, @"asOf": [date stringFromDate:time].lowercaseString};
}

// Never execute Python from an archive directory. Only use the bundled scripts.
static NSURL *pythonSource(void) {
    return [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Source" isDirectory:YES];
}

static NSDictionary *pythonEnvironment(void) {
    NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
    [environment removeObjectForKey:@"PYTHONPATH"];
    [environment removeObjectForKey:@"PYTHONHOME"];
    environment[@"PYTHONDONTWRITEBYTECODE"] = @"1";
    environment[@"PEER_REVIEW_BUNDLED"] = @"1";
    return environment;
}

static int runCommand(NSString *binary, NSArray *arguments) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:binary];
    task.currentDirectoryURL = pythonSource();
    task.environment = pythonEnvironment();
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
    NSString *title = stringValue(row[@"title"]).lowercaseString;
    if (title.length) return title;
    NSString *identifier = stringValue(row[@"id"]);
    return identifier.length ? identifier : row[@"workflow"][@"review_key"];
}

// Use exactly the relative URL emitted by Source/index.html for file-based browser storage.
static NSString *const workbookPath = @"Index%20Tools/Source/reviewer_helper.html";

static NSURL *workbookURL(NSURL *root, NSString *key) {
    if (key.length != 27 || [key rangeOfString:@"^pr-[a-f0-9]{24}$" options:NSRegularExpressionSearch].location != 0) return nil;
    NSURL *base = [NSURL fileURLWithPath:root.path isDirectory:YES];
    NSURL *url = [NSURL URLWithString:workbookPath relativeToURL:base].absoluteURL;
    NSNumber *regular = nil;
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue ||
        ![url.URLByResolvingSymlinksInPath.path isEqual:
            [base.URLByResolvingSymlinksInPath URLByAppendingPathComponent:@"Index Tools/Source/reviewer_helper.html"].path]) return nil;
    return [NSURL URLWithString:[@"#" stringByAppendingString:key] relativeToURL:url].absoluteURL;
}

static NSDictionary *readIndex(NSURL *root, NSDictionary *snapshot) {
    if (!snapshot) return nil;
    NSURL *file = [root URLByAppendingPathComponent:@"Peer-Review-Index.html"];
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
    NSMutableSet *keys = [NSMutableSet set];
    NSCountedSet *states = [NSCountedSet set];
    for (NSDictionary *row in index[@"rows"]) {
        if (![row isKindOfClass:NSDictionary.class] || ![row[@"workflow"] isKindOfClass:NSDictionary.class]) return nil;
        NSDictionary *work = row[@"workflow"];
        NSString *key = stringValue(work[@"review_key"]);
        if (key.length != 27 || [key rangeOfString:@"^pr-[a-f0-9]{24}$" options:NSRegularExpressionSearch].location != 0 ||
            [keys containsObject:key] || ![@[@"open",@"completed",@"needs_confirmation"] containsObject:stringValue(work[@"state"])]) return nil;
        [keys addObject:key];
        [states addObject:work[@"state"]];
    }
    if ([states countForObject:@"open"] != [snapshot[@"open"] unsignedIntegerValue] ||
        [states countForObject:@"completed"] != [snapshot[@"completed"] unsignedIntegerValue] ||
        [states countForObject:@"needs_confirmation"] != [snapshot[@"toConfirm"] unsignedIntegerValue]) return nil;
    return index;
}

static NSString *dueLabel(NSDictionary *work) {
    NSString *due = stringValue(work[@"due_date"]);
    if ([work[@"state"] isEqual:@"completed"]) return @"completed";
    if (!due.length) return @"deadline unknown";
    NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = [NSTimeZone timeZoneWithName:stringValue(work[@"timezone"])] ?: NSTimeZone.localTimeZone;
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_GB"];
    formatter.timeZone = calendar.timeZone;
    formatter.dateFormat = @"yyyy-MM-dd";
    NSDate *date = [formatter dateFromString:due];
    if (!date) return @"check deadline";
    NSInteger days = [calendar components:NSCalendarUnitDay fromDate:[calendar startOfDayForDate:NSDate.date] toDate:date options:0].day;
    NSString *relative = days == 0 ? @"today" : days == 1 ? @"tomorrow" :
        [NSString stringWithFormat:@"%ld day%@ %@", (long)labs(days), labs(days) == 1 ? @"" : @"s", days < 0 ? @"overdue" : @"left"];
    formatter.dateFormat = @"d MMM yyyy";
    NSString *time = stringValue(work[@"deadline_time"]);
    NSString *cutoff = time.length ? [NSString stringWithFormat:@" · %@ %@",time,work[@"timezone"]] : @"";
    return [NSString stringWithFormat:@"%@ · %@%@",relative,[formatter stringFromDate:date].lowercaseString,cutoff];
}

static NSString *pythonPath(void) {
    for (NSString *python in @[@"/usr/local/bin/python3", @"/opt/homebrew/bin/python3", @"/usr/bin/python3"]) {
        if (![NSFileManager.defaultManager isExecutableFileAtPath:python]) continue;
        if (runCommand(python, @[@"-B", @"-c", @"import sys; sys.exit(sys.version_info < (3, 9))"]) == 0) return python;
    }
    return nil;
}

static NSDictionary *decision(NSURL *root, NSArray *args, NSString *version, int *status) {
    *status = -1;
    NSString *python = pythonPath();
    if (!python) return nil;
    NSString *source = [pythonSource() URLByAppendingPathComponent:@"manage_reviews.py"].path;
    if (!source) return nil;
    NSMutableArray *arguments = [@[@"-B", source, @"--root", root.path] mutableCopy];
    if (version) [arguments addObject:@"--apply"];
    [arguments addObject:@"set-review"];
    [arguments addObjectsFromArray:args];
    if (version) [arguments addObjectsFromArray:@[@"--expected-version",version]];
    NSTask *task = [[NSTask alloc] init];
    task.currentDirectoryURL = pythonSource();
    task.environment = pythonEnvironment();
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
    NSString *source = [pythonSource() URLByAppendingPathComponent:@"build_index.py"].path;
    if (![NSFileManager.defaultManager isReadableFileAtPath:source]) {
        return @"could not read the updater. check folder access and whether its files are downloaded.";
    }
    NSString *python = pythonPath();
    if (python) {
        return runCommand(python, @[@"-B", source, @"--root", root.path]) == 0 ? nil :
            @"the rebuild failed. check folder access and the archive updater logs.";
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

@interface PeerReview : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate>
@property NSDictionary *indexData;
@property NSArray *rows;
@property NSSegmentedControl *filter;
@property NSTableView *table;
@property NSButton *resumeButton;
@property NSButton *browserButton;
@property ReviewAssistant *assistant;
@property NSMutableDictionary<NSString *,ReviewWorkspace *> *workspaces;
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
    self.assistant = [ReviewAssistant new];
    self.workspaces = [NSMutableDictionary dictionary];
    NSMenu *bar = [[NSMenu alloc] init];
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [bar addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"referee"];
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
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 600)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
          backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"referee";
    self.window.releasedWhenClosed = NO;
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
    self.filter = [NSSegmentedControl segmentedControlWithLabels:@[@"open",@"to confirm",@"completed"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(showRows)];
    self.filter.selectedSegment = 0;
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
    self.resumeButton = [self button:@"continue reviewing" icon:@"doc.text" action:@selector(resume:)];
    self.browserButton = [self button:@"browser workbook" icon:@"safari" action:@selector(browser:)];
    self.resumeButton.keyEquivalent = @"\r";
    self.editButton = [self button:@"change deadline…" icon:@"calendar" action:@selector(edit:)];
    self.submitButton = [self button:@"record submission…" icon:@"checkmark.circle" action:@selector(edit:)];
    NSStackView *controls = [NSStackView stackViewWithViews:@[self.resumeButton,self.editButton,self.submitButton,self.browserButton]];
    self.refreshButton = [self button:@"refresh index" icon:@"arrow.clockwise" action:@selector(refresh:)];
    NSStackView *tools = [NSStackView stackViewWithViews:@[
        [self button:@"open index" icon:@"list.bullet.rectangle" action:@selector(openIndex:)],
        [self button:@"add files" icon:@"tray.and.arrow.down" action:@selector(openIntake:)],
        [self button:@"archive" icon:@"folder" action:@selector(openArchive:)],
        [self button:@"guide" icon:@"book" action:@selector(openGuide:)],self.refreshButton]];
    self.feedback = [NSTextField wrappingLabelWithString:@""];
    self.feedback.textColor = NSColor.secondaryLabelColor;
    NSStackView *toolbar = [NSStackView stackViewWithViews:@[self.filter,
        [self button:@"ai settings" icon:@"slider.horizontal.3" action:@selector(aiSettings:)]]];
    toolbar.spacing = 16;
    NSStackView *body = vertical(@[heading,metrics,toolbar,scroll,controls,self.feedback,tools],15);
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [self.window.contentView addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
        [body.leadingAnchor constraintEqualToAnchor:self.window.contentView.leadingAnchor constant:26],
        [body.topAnchor constraintEqualToAnchor:self.window.contentView.topAnchor constant:22],
        [body.trailingAnchor constraintEqualToAnchor:self.window.contentView.trailingAnchor constant:-26],
        [body.bottomAnchor constraintEqualToAnchor:self.window.contentView.bottomAnchor constant:-22],
        [scroll.widthAnchor constraintEqualToAnchor:body.widthAnchor],
        [scroll.heightAnchor constraintGreaterThanOrEqualToConstant:135],
        [self.feedback.widthAnchor constraintEqualToAnchor:body.widthAnchor],
        [self.feedback.heightAnchor constraintEqualToConstant:34]
    ]];
    [self.table sizeLastColumnToFit];

    [self reload];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:15 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (NSDictionary *)selected {
    NSInteger number = self.table.selectedRow;
    return number >= 0 && number < (NSInteger)self.rows.count ? self.rows[number] : nil;
}

- (void)updateControls {
    BOOL enabled = self.selected && self.refreshButton.enabled;
    self.resumeButton.enabled = enabled;
    self.browserButton.enabled = enabled;
    self.editButton.enabled = enabled;
    self.submitButton.enabled = enabled;
    self.submitButton.hidden = self.filter.selectedSegment == 2;
    self.editButton.title = @[@"change deadline…",@"mark open…",@"reopen round…"][self.filter.selectedSegment];
}

- (void)tableViewSelectionDidChange:(NSNotification *)note { [self updateControls]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return self.rows.count; }

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)number {
    NSDictionary *row = self.rows[number];
    NSString *title = reviewTitle(row);
    NSTextField *name = label(title,14,NSFontWeightMedium,NSColor.labelColor);
    name.lineBreakMode = NSLineBreakByTruncatingTail;
    name.toolTip = title;
    NSMutableArray *details = [NSMutableArray arrayWithObject:dueLabel(row[@"workflow"])];
    if (stringValue(row[@"id"]).length) [details addObject:row[@"id"]];
    if (stringValue(row[@"venue"]).length) [details addObject:[row[@"venue"] lowercaseString]];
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
    NSString *state = @[@"open",@"needs_confirmation",@"completed"][self.filter.selectedSegment];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *row in self.indexData[@"rows"]) {
        if ([row[@"workflow"][@"state"] isEqual:state]) [rows addObject:row];
    }
    if ([state isEqual:@"open"]) {
        [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSString *left = stringValue(a[@"workflow"][@"due_date"]);
            NSString *right = stringValue(b[@"workflow"][@"due_date"]);
            return [(left.length ? left : @"9999-12-31") compare:(right.length ? right : @"9999-12-31")];
        }];
    }
    self.rows = rows;
    [self.table reloadData];
    if (rows.count) {
        NSUInteger index = [rows indexOfObjectPassingTest:^BOOL(NSDictionary *row, NSUInteger idx, BOOL *stop) {
            return [row[@"workflow"][@"review_key"] isEqual:selectedKey];
        }];
        if (index == NSNotFound) index = 0;
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
        [self.table scrollRowToVisible:index];
    }
    self.feedback.stringValue = !self.indexData ? @"the index and status files could not be matched. refresh the index." :
        rows.count ? @"" : @[@"no open reviews",@"no reviews awaiting confirmation",@"no completed reviews"][self.filter.selectedSegment];
    [self updateControls];
}

- (void)aiSettings:(id)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"ai settings"];
    NSMenuItem *status = [menu addItemWithTitle:[@"active · " stringByAppendingString:self.assistant.providerLabel] action:nil keyEquivalent:@""];
    status.enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    for (NSArray *option in @[@[@"Continue with ChatGPT",@"plan"], @[@"choose local model",@"local"],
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
    NSString *key = self.selected[@"workflow"][@"review_key"];
    ReviewWorkspace *workspace = self.workspaces[key];
    if (!workspace) {
        workspace = [[ReviewWorkspace alloc] initWithRoot:self.root row:self.selected assistant:self.assistant];
        if (!workspace) return;
        self.workspaces[key] = workspace;
        __weak PeerReview *weak = self;
        workspace.onClose = ^{ [weak.workspaces removeObjectForKey:key]; };
    }
    [workspace showWindow:self];
    [workspace.window makeKeyAndOrderFront:nil];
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
    NSURL *url = workbookURL(self.root,self.selected[@"workflow"][@"review_key"]);
    if (!url) {
        self.feedback.stringValue = @"workbook address unavailable. check the index and local files.";
        return;
    }
    // Launch Services drops file URL fragments. Let the browser follow the
    // validated relative link, with a separate local redirect for each key.
    // Safari permits navigation into descendants of the opened file's folder.
    NSString *filename = [NSString stringWithFormat:@".workbook-%@.html",url.fragment];
    NSURL *link = [self.root URLByAppendingPathComponent:filename];
    NSString *destination = [NSString stringWithFormat:@"%@#%@",workbookPath,url.fragment];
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
    NSAlert *prompt = [[NSAlert alloc] init];
    prompt.messageText = sender.title;
    NSString *hint = submitting ? @"actual submission date (optional). leave blank if unknown. this only records your decision locally." :
        reopening ? @"enter the new round’s confirmed deadline. the workbook is shared with the previous round. export its draft before editing." :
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
    if (!submitting && active && stringValue(work[@"deadline_time"]).length)
        [args addObjectsFromArray:@[@"--deadline-time",work[@"deadline_time"]]];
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
        self.updated.stringValue = @"check folder access or reload after the updater finishes";
        return;
    }
    NSString *due = snapshot[@"due"];
    self.deadline.stringValue = due.length ? [@"next due " stringByAppendingString:due] :
        ([snapshot[@"open"] integerValue] ? @"no confirmed deadlines" : @"no open reviews");
    NSUInteger undated = [snapshot[@"undated"] unsignedIntegerValue];
    NSString *status = [@"status as of " stringByAppendingString:snapshot[@"asOf"]];
    self.updated.stringValue = undated ? [NSString stringWithFormat:@"%@  ·  %lu open without a deadline", status, undated] : status;
}

- (void)tick:(NSTimer *)timer { [self reload]; }

- (void)openURL:(NSURL *)url {
    if (![NSFileManager.defaultManager fileExistsAtPath:url.path] || ![NSWorkspace.sharedWorkspace openURL:url]) {
        self.feedback.stringValue = @"could not open this item. check that the archive is available and the app can access the archive folder.";
    }
}

- (void)openIndex:(id)sender { [self openURL:[self.root URLByAppendingPathComponent:@"Peer-Review-Index.html"]]; }
- (void)openIntake:(id)sender { [self openURL:[self.root URLByAppendingPathComponent:@"New Reviews" isDirectory:YES]]; }
- (void)openArchive:(id)sender { [self openURL:self.root]; }
- (void)openGuide:(id)sender { [self openURL:[self.root URLByAppendingPathComponent:@"Index Tools/README.md"]]; }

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
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 3 && strcmp(argv[1], "--check-archive") == 0) {
            NSDictionary *snapshot = readSnapshot([NSURL fileURLWithPath:@(argv[2]) isDirectory:YES]);
            NSDictionary *index = readIndex([NSURL fileURLWithPath:@(argv[2]) isDirectory:YES],snapshot);
            if (!index) return 1;
            for (NSDictionary *row in index[@"rows"]) {
                if (!workbookURL([NSURL fileURLWithPath:@(argv[2]) isDirectory:YES],row[@"workflow"][@"review_key"])) return 1;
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
