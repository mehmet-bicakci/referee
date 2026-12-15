#import "workspace.h"
#import "review-layout.h"
#import "reader.h"
#import "drafts.h"
#import "report.h"
#import "evidence.h"
#import "report-import.h"
#import <WebKit/WebKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *string(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static BOOL validPolicyDate(NSString *value) {
    if (value.length != 10) return NO;
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM-dd";
    NSDate *date = [formatter dateFromString:value];
    return date && [value isEqual:[formatter stringFromDate:date]] && [date compare:NSDate.date] != NSOrderedDescending;
}

// Reconstruct the outgoing assessment from its saved fields. Never forward a
// client-supplied object wholesale, even when the expected fields match.
static NSDictionary *savedAssessment(NSDictionary *draft, NSDictionary *item, NSString *audience) {
    if (![item isKindOfClass:NSDictionary.class] || ![draft[@"notes"] isKindOfClass:NSDictionary.class]) return nil;
    NSString *key = string(item[@"key"]);
    NSRange separator = [key rangeOfString:@"|"];
    if (separator.location == NSNotFound || !separator.location) return nil;
    NSString *design = [key substringToIndex:separator.location];
    NSString *question = [key substringFromIndex:NSMaxRange(separator)];
    NSDictionary *designs = draft[@"designs"], *hidden = draft[@"hidden"];
    if (![design isEqual:@"core"] && (![designs isKindOfClass:NSDictionary.class] || ![@YES isEqual:designs[design]])) return nil;
    if (hidden && (![hidden isKindOfClass:NSDictionary.class] || [@YES isEqual:hidden[key]])) return nil;
    NSDictionary *note = draft[@"notes"][key];
    if (![note isKindOfClass:NSDictionary.class]) return nil;
    NSString *text = string(note[@"text"]), *location = string(note[@"location"]), *route = string(note[@"route"]);
    if (!question.length || ![question isEqual:item[@"question"]] || ![location isEqual:item[@"location"]] ||
        ![text isEqual:item[@"text"]] || ![text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length ||
        ![route isEqual:item[@"route"]]) return nil;
    NSDictionary *targets = @{@"strength":@"author",@"major":@"author",@"minor":@"author",
                              @"editor":@"editor",@"private":@"private"};
    if (![targets[route] isEqual:audience]) return nil;
    return @{@"question":question,@"location":location,@"assessment":text,@"route":route};
}

static NSDictionary *authorizedAssistance(NSDictionary *draft, NSDictionary *data) {
    NSString *mode = string(data[@"mode"]), *scope = string(data[@"scope"]);
    NSString *privacy = string(draft[@"privacy"]), *audience = string(data[@"audience"]);
    NSDictionary *permissions = draft[@"permissions"];
    if (![@"cloud" isEqual:privacy] || ![privacy isEqual:data[@"privacy"]] ||
        ![@[@"translate-only",@"translate",@"polish",@"synthesize"] containsObject:mode] ||
        ![mode isEqual:data[@"policy"]] || ![permissions isKindOfClass:NSDictionary.class] ||
        permissions[mode] != (__bridge id)kCFBooleanTrue || !validPolicyDate(string(draft[@"checked"])) ||
        ![string(draft[@"policySource"]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return nil;
    NSString *language = string(draft[@"language"]);
    if (![mode isEqual:@"polish"] && (![language isEqual:data[@"language"]] ||
        ![language stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)) return nil;
    NSString *text = string(data[@"text"]);
    id context = nil;
    if ([scope isEqual:@"assessment"]) {
        if (![@[@"translate-only",@"translate"] containsObject:mode]) return nil;
        context = savedAssessment(draft,data,audience);
        if (!context) return nil;
    } else if ([scope isEqual:@"report"]) {
        if (![@[@"author",@"editor"] containsObject:audience] || ![draft[@"reports"] isKindOfClass:NSDictionary.class]) return nil;
        NSDictionary *report = draft[@"reports"][audience];
        if (![report isKindOfClass:NSDictionary.class] || ![string(report[@"text"]) isEqual:data[@"text"]]) return nil;
        if ([mode isEqual:@"synthesize"]) {
            NSArray *items = data[@"assessments"];
            if (![items isKindOfClass:NSArray.class] || !items.count) return nil;
            NSMutableArray *selected = [NSMutableArray array];
            NSMutableSet *keys = [NSMutableSet set];
            for (NSDictionary *item in items) {
                NSDictionary *assessment = savedAssessment(draft,item,audience);
                if (!assessment || [keys containsObject:item[@"key"]]) return nil;
                [keys addObject:item[@"key"]];
                [selected addObject:assessment];
            }
            context = selected;
        }
    } else return nil;
    if (context) {
        NSData *bytes = [NSJSONSerialization dataWithJSONObject:context options:NSJSONWritingPrettyPrinted error:nil];
        if (!bytes) return nil;
        text = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    }
    return @{@"mode":mode,@"policy":mode,@"privacy":privacy,@"scope":scope,@"audience":audience,
             @"language":language,@"provider":string(data[@"provider"]),@"text":text};
}

// Keep browser v1 imports within the same bounds as reviewer_helper.html.
// Wrong field types must not silently replace an existing report with blank text.
static BOOL validBrowserWorkbook(NSDictionary *data, NSUInteger bytes) {
    NSDictionary *fields = data[@"fields"];
    NSArray *observations = data[@"observations"];
    if (bytes > 1000000 || ![@1 isEqual:data[@"version"]] ||
        CFGetTypeID((__bridge CFTypeRef)data[@"version"]) == CFBooleanGetTypeID() ||
        ![fields isKindOfClass:NSDictionary.class] ||
        ![observations isKindOfClass:NSArray.class] || observations.count > 100) return NO;
    for (NSString *name in fields) {
        id field = fields[name];
        if ([name hasPrefix:@"check_"]) {
            if (CFGetTypeID((__bridge CFTypeRef)field) != CFBooleanGetTypeID()) return NO;
        } else if (![field isKindOfClass:NSString.class] || [field length] > 100000) return NO;
    }
    for (NSDictionary *item in observations) {
        if (![item isKindOfClass:NSDictionary.class]) return NO;
        for (id field in item.allValues)
            if (![field isKindOfClass:NSString.class] || [field length] > 100000) return NO;
    }
    return YES;
}

static NSString *resource(NSString *name, NSString *extension) {
    NSURL *url = [NSBundle.mainBundle URLForResource:name withExtension:extension];
    return [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
}

// Passphrases stay in native secure fields. Never include them in the web view,
// the review payload, provider settings, user defaults or logs.
static NSString *draftPassword(NSString *action) {
    BOOL create=[action isEqual:@"protect"], remove=[action isEqual:@"remove"];
    NSAlert *prompt=[NSAlert new];
    prompt.messageText=create?@"protect this round’s draft and history?":remove?@"remove draft protection?":@"unlock this review draft";
    prompt.informativeText=create?
        @"Use at least 12 characters. If you lose this passphrase there is no reset. Protects this round’s draft and saved versions only. It cannot erase old copies or protect the manuscript, archive, browser drafts or exports.":
        remove?@"The current draft and its history will be stored without encryption. Enter the existing passphrase to confirm.":
        @"Enter the passphrase for this round. The draft stays unlocked only while the workspace is open.";
    NSSecureTextField *first=[[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,0,390,24)];
    NSSecureTextField *again=[[NSSecureTextField alloc] initWithFrame:first.frame];
    first.placeholderString=@"draft passphrase";again.placeholderString=@"repeat draft passphrase";
    NSStackView *fields=[NSStackView stackViewWithViews:create?@[first,again]:@[first]];
    fields.orientation=NSUserInterfaceLayoutOrientationVertical;
    fields.alignment=NSLayoutAttributeWidth;
    fields.frame=NSMakeRect(0,0,390,create?58:26);
    prompt.accessoryView=fields;prompt.window.initialFirstResponder=first;
    [prompt addButtonWithTitle:create?@"protect draft":remove?@"remove protection":@"unlock"];
    [prompt addButtonWithTitle:@"cancel"];
    while([prompt runModal]==NSAlertFirstButtonReturn){
        NSString *value=first.stringValue;
        if(value.length && (!create || (value.length>=12&&[again.stringValue isEqual:value])))return value;
        prompt.informativeText=create?@"Enter the same passphrase twice, at least 12 characters. There is no reset.":@"Enter a passphrase or cancel.";
    }
    return nil;
}

static NSDictionary *readLocalDraft(ReviewDraftStore *store, NSError **error) {
    NSError *issue=nil;
    NSDictionary *draft=[store loadDraft:&issue];
    if(!draft && store.needsUnlock){
        __block NSString *password=nil;
        void (^ask)(void)=^{password=draftPassword(@"unlock");};
        if(NSThread.isMainThread)ask();else dispatch_sync(dispatch_get_main_queue(),ask);
        if(password){
            issue=nil;
            draft=[store unlockWithPassphrase:password error:&issue];
        } else issue=[NSError errorWithDomain:@"local.peer-review.drafts" code:2
           userInfo:@{NSLocalizedDescriptionKey:@"draft remains locked. no changes made."}];
    }
    if(!draft && error)*error=issue;
    return draft;
}

@interface ReviewWorkspace () <WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate>
@property WKWebView *web;
@property ReviewReader *reader;
@property ReviewDraftStore *store;
@property ReviewAssistant *assistant;
@property NSDictionary *row;
@property NSDictionary *draft;
@property NSUInteger scanID;
@property BOOL unsaved;
@property BOOL ready;
@property NSURL *root;
@property (readwrite, copy) NSString *draftKey;
@property NSArray<NSDictionary *> *earlierRounds;
@property NSString *assistanceLevel;
@property NSSplitView *reviewSplit;
@property NSString *assistancePolicy;
@property NSString *assistanceProvider;
@property NSUInteger assistanceGeneration;
@property NSUInteger importGeneration;
@end

@implementation ReviewWorkspace
+ (NSDictionary *)prepareDraftAtRoot:(NSURL *)root row:(NSDictionary *)row error:(NSError **)error {
    NSString *draftKey=ReviewDraftKey(row[@"workflow"]),*archiveKey=string(row[@"key"]);
    if(!draftKey.length || !archiveKey.length) {
        if(error)*error=[NSError errorWithDomain:@"local.peer-review.drafts" code:1 userInfo:
            @{NSLocalizedDescriptionKey:@"the review has no verified draft key."}];
        return nil;
    }
    ReviewDraftStore *store=[[ReviewDraftStore alloc] initWithRoot:root key:draftKey archiveKey:archiveKey];
    if(![store isCurrentRound]){
        if(error)*error=[NSError errorWithDomain:@"local.peer-review.drafts" code:1 userInfo:
            @{NSLocalizedDescriptionKey:@"could not verify the current round. check that the archive is available locally, then refresh."}];
        return nil;
    }
    NSDictionary *draft=readLocalDraft(store,error);
    return draft?@{@"store":store,@"draft":draft,@"draftKey":draftKey}:nil;
}

- (instancetype)initWithRoot:(NSURL *)root row:(NSDictionary *)row assistant:(ReviewAssistant *)assistant
                  prepared:(NSDictionary *)prepared {
    if(![prepared[@"store"] isKindOfClass:ReviewDraftStore.class]||![prepared[@"draft"] isKindOfClass:NSDictionary.class]||
       ![ReviewDraftKey(row[@"workflow"]) isEqual:prepared[@"draftKey"]])return nil;
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    NSRect frame = NSMakeRect(0,0,MIN(1450,screen.size.width-40),MIN(940,screen.size.height-80));
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    self = [super initWithWindow:window];
    if (!self) return nil;
    _row = row;
    _root = root;
    _assistant = assistant;
    NSDictionary *workflow = row[@"workflow"];
    _draftKey = prepared[@"draftKey"];
    _store = prepared[@"store"];
    _draft = prepared[@"draft"];
    NSMutableArray *earlier = [NSMutableArray array];
    NSArray *rounds = workflow[@"native_rounds"] ?: @[];
    for (NSInteger i = (NSInteger)rounds.count - 2; i >= 0; i--) {
        NSDictionary *r = rounds[i];
        NSString *key = ReviewDraftKey(@{@"review_key":workflow[@"review_key"],@"native_rounds":@[r]});
        NSString *opened = string(r[@"opened_at"]);
        NSString *label = opened.length >= 10 ? [@"revision opened " stringByAppendingString:[opened substringToIndex:10]] : @"earlier revision";
        [earlier addObject:@{@"key":key,@"label":label}];
    }
    if (rounds.count) [earlier addObject:@{@"key":workflow[@"review_key"],@"label":@"earlier draft · round not recorded"}];
    _earlierRounds = earlier;
    window.title = @"referee · review workspace";
    window.delegate = self;
    window.releasedWhenClosed = NO;
    window.contentMinSize = NSMakeSize(890,510);
    [window center];
    NSSplitView *split = [[NSSplitView alloc] initWithFrame:window.contentView.bounds];
    self.reviewSplit=split;
    window.collectionBehavior |= NSWindowCollectionBehaviorFullScreenPrimary;
    split.vertical = YES;
    split.dividerStyle = NSSplitViewDividerStyleThin;
    split.autoresizingMask = NSViewWidthSizable|NSViewHeightSizable;
    _reader = [[ReviewReader alloc] initWithRoot:root sources:row[@"sources"]];
    [_reader configureKeptPDFs:[[ReviewKeptPDFs alloc] initWithArchive:root row:row]];
    [_reader restorePaths:_draft[@"attachments"] ?: @[]];
    __weak ReviewWorkspace *weak = self;
    _reader.canKeep=^BOOL{ return [weak.store isCurrentRound]; };
    _reader.onNotice=^(NSString *notice){[weak call:@"notify" value:notice];};
    _reader.onCapture=^(NSDictionary *capture){
        if(weak.ready && [weak.store isCurrentRound]) [weak call:@"receiveCapture" value:capture];
        else [weak call:@"notify" value:@"check the current review round before adding a selection."];
    };
    _reader.onReadingPosition=^(NSDictionary *pin){
        if(weak.ready && pin) [weak call:@"readingPositionChanged" value:pin];
    };
    _reader.onDocument = ^{ [weak scan]; };
    _reader.onChange = ^{ [weak persist:weak.draft sequence:@0]; };
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config.userContentController addScriptMessageHandler:self name:@"review"];
    _web = [[WKWebView alloc] initWithFrame:NSMakeRect(0,0,500,frame.size.height) configuration:config];
    _web.navigationDelegate = self;
    split.arrangesAllSubviews = NO;
    [split addArrangedSubview:_reader];
    [split addArrangedSubview:_web];
    [window.contentView addSubview:split];
    NSDictionary *viewOptions = [_draft[@"appearance"] isKindOfClass:NSDictionary.class] ? _draft[@"appearance"] : nil;
    setReviewLayout(split, _reader, @"review", string(viewOptions[@"paperSide"]));
    NSString *html = resource(@"workspace",@"html");
    for (NSString *name in @[@"methods",@"review-tools",@"workspace",@"sessions",@"annotations",@"revisions",@"consistency",@"report-edits",@"journal-forms"]) {
        NSString *marker=[NSString stringWithFormat:@"/*%@*/",name];
        html=[html stringByReplacingOccurrencesOfString:marker withString:resource(name,@"js")];
    }
    [_web loadHTMLString:html baseURL:nil];
    return self;
}

- (void)webView:(WKWebView *)web decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))handler {
    handler([action.request.URL.absoluteString isEqual:@"about:blank"] ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)call:(NSString *)name value:(id)value {
    if (!self.web) return;
    NSString *code = [NSString stringWithFormat:@"return %@(payload)",name];
    [self.web callAsyncJavaScript:code arguments:@{@"payload":value} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id output, NSError *error) {
            if (error && self.web) self.window.title = @"workspace unavailable · reopen to recover your saved draft";
        }];
}

- (void)refreshManagedFiles {
    if(self.ready) [self.reader refreshManagedFiles];
}

- (void)start {
    self.reader.externalAllowed = NO;
    self.importGeneration++;
    self.assistanceLevel=@"manual";
    self.assistancePolicy=nil;
    self.assistanceProvider=nil;
    self.assistanceGeneration++;
    BOOL hasSavedDraft = self.draft.count > 0;
    NSMutableDictionary *session = [self.draft mutableCopy];
    [session removeObjectsForKeys:@[@"reviewerPersonas",@"panelPersonas"]];
    session[@"privacy"] = @"strict";
    session[@"permissions"] = @{};
    session[@"external"] = @NO;
    session[@"policy"] = @"off";
    self.draft = session;
    self.ready = YES;
    NSString *title = string(self.row[@"title"]);
    NSString *identifier = string(self.row[@"id"]);
    NSString *venue = string(self.row[@"venue"]);
    NSString *meta = [@[identifier, venue] componentsJoinedByString:identifier.length && venue.length ? @"  ·  " : @""];
    NSString *opened = string([self.row[@"workflow"][@"native_rounds"] lastObject][@"opened_at"]);
    if (opened.length >= 10) meta = [@[meta,[@"revision opened " stringByAppendingString:[opened substringToIndex:10]]] componentsJoinedByString:@" · "];
    if ([self.row[@"keptOnly"] boolValue]) meta=[meta stringByAppendingString:@" · kept PDFs · archive entry unavailable"];
    [self call:@"start" value:@{@"title":title.length ? title : (identifier.length ? identifier : @"referee · review workspace"),
        @"meta":meta,@"draft":self.draft,@"protected":@(self.store.isProtected),@"exists":@(hasSavedDraft),
        @"history":self.store.history,@"savedAt":self.store.lastSavedLabel,@"provider":self.assistant.providerLabel,@"earlierRounds":self.earlierRounds}];
    NSDictionary *initialPin=[self.reader pinCurrentPage];
    NSDictionary *appearance=[self.draft[@"appearance"] isKindOfClass:NSDictionary.class]?self.draft[@"appearance"]:nil;
    if(initialPin && !([appearance[@"resume"] isEqual:@YES] && self.draft[@"readingPlace"]))
        [self call:@"readingPositionChanged" value:initialPin];
    [self scan];
}

- (NSString *)writingPolicySignature {
    NSString *source=[string(self.draft[@"policySource"]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *date=string(self.draft[@"checked"]);
    return source.length && validPolicyDate(date) ? [NSString stringWithFormat:@"%@ | %@",source,date] : nil;
}

- (void)changeWorkspaceLevel:(NSString *)level {
    if (![@[@"manual",@"writing"] containsObject:level]) return;
    if ([level isEqual:@"writing"]) {
        NSString *signature=self.writingPolicySignature;
        NSDictionary *permissions=self.draft[@"permissions"];
        BOOL permitted=NO;
        for (NSString *action in @[@"polish",@"translate-only",@"translate",@"synthesize"])
            if ([permissions isKindOfClass:NSDictionary.class] && permissions[action]==(__bridge id)kCFBooleanTrue) permitted=YES;
        if (!signature || !permitted || self.unsaved || ![self.store isCurrentRound] ||
            ![self.draft[@"privacy"] isEqual:@"cloud"] || [self.assistant.providerLabel isEqual:@"off"]) {
            [self call:@"assistanceChanged" value:@{@"level":self.assistanceLevel ?: @"manual",
                @"error":@"record the journal policy and date in settings, choose an approved provider and permit a writing task first."}];
            return;
        }
        self.assistancePolicy=signature;
        self.assistanceProvider=self.assistant.providerLabel;
    } else {
        self.assistancePolicy=nil;
        self.assistanceProvider=nil;
    }
    self.assistanceLevel=level;
    self.assistanceGeneration++;
    [self call:@"assistanceChanged" value:@{@"level":level}];
}

- (void)importReviewReport:(NSDictionary *)data {
    NSString *request=string(data[@"request"]), *audience=string(data[@"audience"]);
    if (!request.length || request.length>24) return;
    if (![@[@"mixed",@"author",@"editor"] containsObject:audience] || ![self.store isCurrentRound]) {
        [self call:@"reportImportResult" value:@{@"request":request,@"error":@"this review round is not writable. reopen the current round to import a report."}];
        return;
    }
    NSUInteger generation=++self.importGeneration;
    NSOpenPanel *panel=NSOpenPanel.openPanel;
    NSMutableArray *types=[NSMutableArray arrayWithArray:@[UTTypePDF,UTTypePlainText]];
    for (NSString *ext in @[@"docx",@"md",@"markdown"]) {
        UTType *type=[UTType typeWithFilenameExtension:ext]; if (type) [types addObject:type];
    }
    panel.allowedContentTypes=types;
    if ([panel runModal]!=NSModalResponseOK) {
        [self call:@"reportImportResult" value:@{@"request":request,@"cancelled":@YES}];
        return;
    }
    if (generation!=self.importGeneration || ![self.store isCurrentRound]) {
        [self call:@"reportImportResult" value:@{@"request":request,@"error":@"the review round changed. no report was imported."}];
        return;
    }
    NSURL *url=panel.URL;
    __weak typeof(self) weakSelf=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSDictionary *result=ReviewImportRead(url,audience);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) workspace=weakSelf;
            if (!workspace.web || generation!=workspace.importGeneration) return;
            NSMutableDictionary *reply=[([workspace.store isCurrentRound] ? result :
                @{@"error":@"the review round changed. no report was imported."}) mutableCopy];
            reply[@"request"]=request;
            [workspace call:@"reportImportResult" value:reply];
        });
    });
}

- (void)showEarlierRound:(NSDictionary *)request {
    NSString *key = string(request[@"key"]);
    NSString *audience = string(request[@"audience"]);
    if (![@[@"author",@"editor"] containsObject:audience]) return;
    NSDictionary *choice = nil;
    for (NSDictionary *r in self.earlierRounds) {
        if ([r[@"key"] isEqual:key]) { choice = r; break; }
    }
    if (!choice || [key isEqual:self.draftKey]) return;
    ReviewDraftStore *previous = [[ReviewDraftStore alloc] initWithRoot:self.root key:key];
    NSError *error = nil;
    NSDictionary *candidate = readLocalDraft(previous,&error);
    NSDictionary *reports = [candidate[@"reports"] isKindOfClass:NSDictionary.class] ? candidate[@"reports"] : nil;
    NSDictionary *report = [reports[audience] isKindOfClass:NSDictionary.class] ? reports[audience] : nil;
    NSDictionary *copies=[candidate[@"submittedCopies"] isKindOfClass:NSDictionary.class] ? candidate[@"submittedCopies"] : nil;
    NSDictionary *copy=[copies[audience] isKindOfClass:NSDictionary.class] ? copies[audience] : nil;
    NSString *token=string(request[@"request"]);
    [self call:[token hasPrefix:@"rev-"]?@"revisionEarlierResult":@"earlierRoundReport" value:@{
         @"request":token,@"submittedText":string(copy[@"text"]),@"confirmedAt":string(copy[@"confirmedAt"]),@"key":key,@"audience":audience,@"text":string(report[@"text"]),
         @"error":candidate ? @"" : @"the earlier draft could not be read. nothing was changed."}];
}

- (void)scan {
    if (!self.ready) return;
    NSUInteger current = ++self.scanID;
    NSString *path = self.reader.currentPath;
    [self call:@"evidenceUpdate" value:@{@"hits":@[],@"status":path ? @"searching this pdf locally…" : @"select a pdf in the reader to see page matches."}];
    if (!path) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSArray *hits = ReviewEvidence(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.scanID != current || !self.web) return;
            [self call:@"evidenceUpdate" value:@{@"hits":hits,@"status":hits.count ? @"select a section to see matching pages." : @"no matches found. check the file manually."}];
        });
    });
}

- (BOOL)persist:(NSDictionary *)draft sequence:(NSNumber *)sequence {
    NSMutableDictionary *next = [draft mutableCopy];
    next[@"attachments"] = self.reader.extraPaths;
    // Keep saved results and provenance, not retired preferences or permissions.
    [next removeObjectsForKeys:@[@"reviewerPersonas",@"panelPersonas"]];
    if ([next[@"privacy"] isEqual:@"local"]) {
        next[@"privacy"] = @"strict";
        next[@"permissions"] = @{};
        next[@"policy"] = @"off";
    }
    NSError *error = nil;
    if(![string(next[@"privacy"]) isEqual:string(self.draft[@"privacy"])] ||
       ![string(next[@"policySource"]) isEqual:string(self.draft[@"policySource"])] ||
       ![string(next[@"checked"]) isEqual:string(self.draft[@"checked"])]){
        BOOL hadApproval=!!self.assistancePolicy;
        self.assistanceGeneration++;
        self.assistancePolicy=nil;
        self.assistanceProvider=nil;
        self.assistanceLevel=@"manual";
        if(hadApproval)[self call:@"assistanceChanged" value:@{@"level":@"manual"}];
    }
    self.draft = next;
    BOOL ok = [self.store saveDraft:next error:&error];
    self.unsaved = !ok;
    self.window.documentEdited = !ok;
    [self call:@"saved" value:@{@"sequence":sequence,@"history":self.store.history,@"savedAt":self.store.lastSavedLabel,
        @"error":ok ? @"" : @"unsaved · export a backup in settings before closing"}];
    if (!ok) [self call:@"notify" value:error.localizedDescription ?: @"reopen this workspace to check the stored version."];
    return ok;
}

- (BOOL)confirm:(NSString *)title detail:(NSString *)detail action:(NSString *)action {
    NSAlert *prompt = [NSAlert new];
    prompt.messageText = title;
    prompt.informativeText = detail;
    [prompt addButtonWithTitle:@"cancel"];
    [prompt addButtonWithTitle:action];
    return [prompt runModal] == NSAlertSecondButtonReturn;
}

- (NSString *)backupPassphrase:(BOOL)creating {
    NSAlert *prompt = [NSAlert new];
    prompt.messageText = creating ? @"protect your private backup" : @"unlock this private backup";
    prompt.informativeText = creating ?
        @"use at least 12 characters. keep the passphrase separately. there is no reset. this backup contains both reports, private notes and activity, but no linked files or history." :
        @"enter the passphrase used when saving this native backup.";
    NSSecureTextField *secret = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,0,390,24)];
    NSSecureTextField *again = [[NSSecureTextField alloc] initWithFrame:secret.frame];
    secret.placeholderString = @"passphrase";
    again.placeholderString = @"repeat passphrase";
    NSStackView *fields = [NSStackView stackViewWithViews:creating ? @[secret,again] : @[secret]];
    fields.orientation = NSUserInterfaceLayoutOrientationVertical;
    fields.alignment = NSLayoutAttributeWidth;
    fields.frame = NSMakeRect(0,0,390,creating ? 58 : 26);
    prompt.accessoryView = fields;
    prompt.window.initialFirstResponder = secret;
    [prompt addButtonWithTitle:creating ? @"encrypt" : @"unlock"];
    [prompt addButtonWithTitle:@"cancel"];
    while ([prompt runModal] == NSAlertFirstButtonReturn) {
        NSString *password = secret.stringValue;
        if (password.length && (!creating || (password.length >= 12 && [password isEqual:again.stringValue])))
            return password;
        prompt.informativeText = creating ? @"enter the same passphrase twice, at least 12 characters." : @"enter a passphrase.";
    }
    return nil;
}

- (void)backup:(NSDictionary *)draft {
    NSString *password = [self backupPassphrase:YES];
    if (!password) return;
    NSMutableDictionary *copy = [draft mutableCopy];
    [copy removeObjectForKey:@"attachments"];
    NSDictionary *data = @{@"native":@1,@"review_key":self.row[@"workflow"][@"review_key"],@"draft_key":self.draftKey,@"draft":copy};
    NSData *plain = [NSJSONSerialization dataWithJSONObject:data options:0 error:nil];
    if (!plain || plain.length >= 16000000) {
        [self call:@"notify" value:@"backup not saved. this draft exceeds the import limit or is invalid."];
        return;
    }
    NSData *box = SealReviewBackup(plain,password);
    NSData *bytes = box ? [NSJSONSerialization dataWithJSONObject:@{@"referee_backup":@1,
        @"sealed":[box base64EncodedStringWithOptions:0]} options:NSJSONWritingWithoutEscapingSlashes error:nil] : nil;
    if (!bytes) {
        [self call:@"notify" value:@"encryption failed. no backup was saved."];
        return;
    }
    NSSavePanel *panel = NSSavePanel.savePanel;
    panel.allowedContentTypes = @[UTTypeJSON];
    panel.nameFieldStringValue = @"private-review.encrypted.json";
    if ([panel runModal] != NSModalResponseOK) return;
    NSError *error = nil;
    if (![bytes writeToURL:panel.URL options:NSDataWritingAtomic error:&error]) [NSApp presentError:error];
    else [self call:@"notify" value:@"encrypted backup saved. keep your passphrase separately."];
}

- (void)showDraftCheckpoint:(NSDictionary *)request {
    NSString *identifier=string(request[@"id"]),*audience=string(request[@"audience"]),*token=string(request[@"request"]);
    if(!identifier.length || !token.length || ![@[@"author",@"editor"] containsObject:audience])return;
    if(![self.store isCurrentRound]){
        [self call:@"draftCheckpoint" value:@{@"id":identifier,@"audience":audience,@"request":token,@"exists":@NO,
            @"error":@"the round is no longer current. reopen before restoring a draft."}];return;
    }
    NSDictionary *entry=[self.store previewVersion:identifier],*candidate=entry[@"draft"];
    NSDictionary *reports=[candidate[@"reports"] isKindOfClass:NSDictionary.class]?candidate[@"reports"]:nil;
    NSDictionary *report=[reports[audience] isKindOfClass:NSDictionary.class]?reports[audience]:nil;
    [self call:@"draftCheckpoint" value:@{@"id":identifier,@"audience":audience,@"request":token,@"label":string(entry[@"label"]),
        @"exists":@(entry!=nil),@"text":string(report[@"text"])}];
}

- (void)replace:(NSDictionary *)next {
    if (!next || self.unsaved || ![self confirm:@"restore this draft?" detail:@"this replaces your current workspace notes and reports. save an independent backup first." action:@"restore"]) return;
    NSDictionary *prior=self.draft;
    NSArray *priorPaths=self.reader.extraPaths;
    self.reader.externalAllowed = NO;
    [self.reader restorePaths:next[@"attachments"] ?: @[]];
    [self.store checkpointBeforeNextSave];
    if ([self persist:next sequence:@0]) {
        self.ready = NO;
        [self start];
    } else {
        self.draft=prior;
        [self.reader restorePaths:priorPaths];
        self.unsaved=NO;
        self.window.documentEdited=NO;
        [self call:@"saved" value:@{@"sequence":@0,@"history":self.store.history,@"savedAt":self.store.lastSavedLabel,
            @"error":@""}];
        [self call:@"notify" value:@"restore failed; the current saved draft was kept."];
    }
}

- (void)importDraft {
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowedContentTypes = @[UTTypeJSON];
    if ([panel runModal] != NSModalResponseOK) return;
    NSData *bytes = [NSData dataWithContentsOfURL:panel.URL options:NSDataReadingMappedIfSafe error:nil];
    NSDictionary *data = bytes.length && bytes.length < 22000000 ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
    if ([data isKindOfClass:NSDictionary.class] && data[@"referee_backup"]) {
        if (![@1 isEqual:data[@"referee_backup"]] || ![data[@"sealed"] isKindOfClass:NSString.class]) {
            [self call:@"notify" value:@"unsupported backup version."];
            return;
        }
        NSString *password = [self backupPassphrase:NO];
        if (!password) return;
        NSData *box = [[NSData alloc] initWithBase64EncodedString:data[@"sealed"] options:0];
        bytes = OpenReviewBackup(box,password);
        data = bytes.length ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
        if (!data) {
            [self call:@"notify" value:@"wrong passphrase or damaged backup. nothing changed."];
            return;
        }
    }
    if (bytes.length >= 16000000) data = nil;
    if ([data isKindOfClass:NSDictionary.class] && [self.row[@"workflow"][@"review_key"] isEqual:data[@"review_key"]]) {
        BOOL legacyRound = [self.draftKey isEqual:self.row[@"workflow"][@"review_key"]];
        if ([@1 isEqual:data[@"native"]] && [data[@"draft"] isKindOfClass:NSDictionary.class]) {
            if (!(data[@"draft_key"] ? [self.draftKey isEqual:data[@"draft_key"]] : legacyRound)) {
                [self call:@"notify" value:@"this backup belongs to an earlier or unrecorded round. the current draft was not changed."];
                return;
            }
            NSMutableDictionary *next = [data[@"draft"] mutableCopy];
            // Imported paths are untrusted. Keep the current user-selected files.
            next[@"attachments"] = self.reader.extraPaths;
    // Keep saved results and provenance, not retired preferences or permissions.
    [next removeObjectsForKeys:@[@"reviewerPersonas",@"panelPersonas"]];
    if ([next[@"privacy"] isEqual:@"local"]) {
        next[@"privacy"] = @"strict";
        next[@"permissions"] = @{};
        next[@"policy"] = @"off";
    }
            next[@"policy"] = @"off";
            [self call:@"validateImport" value:next];
            return;
        }
        NSDictionary *fields = data[@"fields"];
        if (validBrowserWorkbook(data, bytes.length)) {
            if (!legacyRound) {
                [self call:@"notify" value:@"the browser workbook is not linked to this round. open it separately for reference."];
                return;
            }
            [self replace:@{@"legacy":data,@"attachments":self.reader.extraPaths,@"reports":@{@"author":@{@"text":string(fields[@"report"])},
                @"editor":@{@"text":string(fields[@"editor_note"])}}}];
            return;
        }
    }
    [self call:@"notify" value:@"choose a valid backup for this assignment."];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (!message.frameInfo.isMainFrame || ![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *data = message.body;
    NSString *type = data[@"type"];
    if ([type isEqual:@"ready"]) [self start];
    else if ([type isEqual:@"save"]) {
        if([@YES isEqual:data[@"checkpoint"]])[self.store checkpointBeforeNextSave];
        [self persist:data[@"draft"] sequence:data[@"sequence"]];
    } else if ([type isEqual:@"protect-draft"]) {
        BOOL protect=[@YES isEqual:data[@"enable"]];
        if(self.unsaved || self.store.isProtected==protect || ![self.store isCurrentRound]){
            [self call:@"notify" value:@"check for unsaved edits or a changed round before changing protection."];return;
        }
        NSString *password=draftPassword(protect?@"protect":@"remove");
        if(!password)return;
        NSError *error=nil;
        BOOL ok=protect?[self.store protectWithPassphrase:password error:&error]:
                        [self.store removeProtectionWithPassphrase:password error:&error];
        if(!ok){[self call:@"notify" value:error.localizedDescription?:@"could not change protection."];return;}
        [self call:@"protectionChanged" value:@{@"protected":@(self.store.isProtected),@"savedAt":self.store.lastSavedLabel}];
    } else if ([type isEqual:@"checkpoint-next"]) {
        if(self.unsaved||!self.store.lastSavedLabel.length||![self.store isCurrentRound]){
            [self call:@"notify" value:@"save your edits and check the current round first."];return;
        }
        [self.store checkpointBeforeNextSave];
        [self call:@"notify" value:@"your current version will enter draft history on the next change."];
    }
    else if ([type isEqual:@"earlier-round"]) [self showEarlierRound:data];
    else if ([type isEqual:@"assistance-level"]) [self changeWorkspaceLevel:string(data[@"level"])];
    else if ([type isEqual:@"report-import"]) [self importReviewReport:data];
    else if ([type isEqual:@"find"]) [self.reader findTerm:string(data[@"term"])];
    else if ([type isEqual:@"page"]) [self.reader showPage:[data[@"number"] unsignedIntegerValue]];
    else if ([type isEqual:@"layout"]) {
        setReviewLayout(self.reviewSplit, self.reader, string(data[@"mode"]), string(data[@"paperSide"]));
    } else if ([type isEqual:@"fullscreen"]) [self.window toggleFullScreen:nil];
    else if ([type isEqual:@"open-capture"]) {
        __weak ReviewWorkspace *weak=self;
        [self.reader openCapture:data[@"capture"] completion:^(NSString *message) {
            [weak call:@"notify" value:message];
        }];
    } else if ([type isEqual:@"revision-page"] || [type isEqual:@"consistency-page"]) {
        NSString *token=string(data[@"request"]);
        if(!token.length || token.length>96)return;
        NSString *callback=[type isEqual:@"revision-page"] ? @"revisionPageResult" : @"consistencyPDF";
        __weak ReviewWorkspace *weak=self;
        void (^reply)(NSDictionary *)=^(NSDictionary *result){
            NSMutableDictionary *answer=[result mutableCopy];
            answer[@"request"]=token;
            [weak call:callback value:answer];
        };
        if(![self.store isCurrentRound]) reply(@{@"error":@"check the current review round first."});
        else if([data[@"pinOnly"] isEqual:@YES]) {
            NSDictionary *pin=[self.reader pinCurrentPage];
            reply(pin ? @{@"pin":pin} : @{@"error":@"open a readable local pdf before attaching a page."});
        } else [self.reader currentPageText:reply];
    }
    else if ([type isEqual:@"question-evidence"]) {
        NSString *question=string(data[@"question"]), *hint=string(data[@"hint"]), *phrase=string(data[@"phrase"]);
        NSString *request=string(data[@"request"]);
        if(!request.length || request.length>24 || !question.length || question.length>1500 || hint.length>1500 || phrase.length>300)return;
        __weak ReviewWorkspace *weak=self;
        void (^finish)(NSDictionary *)=^(NSDictionary *result){
            NSMutableDictionary *answer=[result mutableCopy];
            answer[@"request"]=request;
            [weak call:@"questionEvidenceFound" value:answer];
        };
        if([@YES isEqual:data[@"linked"]]){
            [self.reader linkedEvidenceForQuestion:question hint:hint phrase:phrase completion:finish];
        } else [self.reader evidenceForQuestion:question hint:hint phrase:phrase completion:finish];
    }
    else if ([type isEqual:@"verify-pins"]) {
        NSString *request=string(data[@"request"]);
        if(!request.length || request.length>24)return;
        __weak ReviewWorkspace *weak=self;
        [self.reader verifySourcePins:data[@"pins"] completion:^(NSDictionary *result){
            NSMutableDictionary *answer=[result mutableCopy];
            answer[@"request"]=request;
            [weak call:@"sourcePinsVerified" value:answer];
        }];
    }
    else if ([type isEqual:@"capture-pin"]) {
        NSDictionary *pin=[self.store isCurrentRound] ? [self.reader pinCurrentPage] : nil;
        [self call:@"capturedPagePin" value:@{@"request":string(data[@"request"]),@"pin":pin ?: NSNull.null,
            @"error":pin ? @"" : @"open a readable local pdf of up to 128 mb and check the current review round before pinning."}];
    } else if ([type isEqual:@"open-pin"]) {
        __weak ReviewWorkspace *weak=self;
        [self.reader openPinnedPage:data[@"pin"] completion:^(NSString *message) {
            [weak call:@"notify" value:message];
        }];
    }
    else if ([type isEqual:@"external"]) {
        self.reader.externalAllowed = [@YES isEqual:data[@"allow"]] &&
            [self confirm:@"allow external links and system previews for this review?"
                detail:@"external content may reveal your network address, account or visit time. system previews can load remote resources. links will still ask before opening in your browser. this resets on reopening."
                action:@"allow for this session"];
        [self call:@"externalChanged" value:@(self.reader.externalAllowed)];
    } else if ([type isEqual:@"link"]) {
        if (!self.reader.externalAllowed) {
            [self call:@"notify" value:@"external links are blocked. check settings for this session."];
            return;
        }
        NSURL *url = [NSURL URLWithString:string(data[@"url"])];
        if (![url.scheme.lowercaseString isEqual:@"https"] || !url.host.length || url.user || url.password) {
            [self call:@"notify" value:@"a valid https link is required."];
        } else if ([self confirm:@"open external link?" detail:[@"a unique link or signed-in browser may identify you to the authors. check the destination.\n\n" stringByAppendingString:url.absoluteString] action:@"open in browser"]) {
            [NSWorkspace.sharedWorkspace openURL:url];
        }
    } else if ([type isEqual:@"configure"]) {
        NSString *action = string(data[@"action"]);
        NSString *mode = string(self.draft[@"privacy"]);
        if (!([@[@"off",@"signout"] containsObject:action] ||
              ([mode isEqual:@"cloud"] && [@[@"api",@"plan"] containsObject:action]))) return;
        [self.assistant connect:data[@"action"] window:self.window completion:^(NSString *message) {
            [self call:@"configured" value:self.assistant.providerLabel];
            [self call:@"notify" value:message];
        }];
    } else if ([type isEqual:@"request"]) {
        NSString *requestID = string(data[@"requestID"]);
        BOOL writing=[self.assistanceLevel isEqual:@"writing"] &&
            [self.assistancePolicy isEqual:self.writingPolicySignature] &&
            [self.assistanceProvider isEqual:self.assistant.providerLabel];
        NSDictionary *payload = self.unsaved || !writing || ![self.store isCurrentRound] ? nil : authorizedAssistance(self.draft,data);
        if (!payload || !requestID.length) {
            [self call:@"answer" value:@{@"requestID":requestID,@"error":@"check the saved assessment, audience and journal permissions before requesting assistance."}];
            return;
        }
        NSString *usedProvider = self.assistant.providerLabel;
        NSUInteger generation=self.assistanceGeneration;
        [self.assistant request:payload window:self.window completion:^(NSString *output, NSString *error) {
            if(generation!=self.assistanceGeneration||self.unsaved||![self.store isCurrentRound]||
               ![usedProvider isEqual:self.assistant.providerLabel]||!authorizedAssistance(self.draft,data)){
                [self call:@"answer" value:@{@"requestID":requestID,@"error":@"the round, permission or text changed. no edit was used."}];
                return;
            }
            [self call:@"answer" value:@{@"requestID":requestID,@"provider":usedProvider,@"output":output ?: @"",@"error":error ?: @""}];
        }];
    } else if ([type isEqual:@"export"]) {
        NSString *request=string(data[@"request"]),*target=string(data[@"audience"]);
        NSString *format=string(data[@"format"]),*text=string(data[@"text"]);
        __weak typeof(self) weakSelf=self;
        void (^result)(NSString *)=^(NSString *status){
            if(request.length)[weakSelf call:@"reportExportResult"
                value:@{@"request":request,@"audience":target,@"status":status}];
        };
        if (![self.store isCurrentRound] || ![@[@"author",@"editor"] containsObject:target] ||
            ![text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
            [self call:@"notify" value:@"the current review round, audience or text could not be verified. check the report before exporting."];
            result(@"failed");
            return;
        }
        if ([format isEqual:@"copy"]) {
            NSPasteboard *board = NSPasteboard.generalPasteboard;
            [board prepareForNewContentsWithOptions:NSPasteboardContentsCurrentHostOnly];
            if (![board setString:text forType:NSPasteboardTypeString]) {
                [self call:@"notify" value:@"could not copy the report."];
                result(@"failed");
                return;
            }
            [board setData:NSData.data forType:@"org.nspasteboard.ConcealedType"];
            NSInteger change = board.changeCount;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if (board.changeCount == change) [board clearContents];
            });
            [self call:@"notify" value:@"copied on this mac. clears in one minute if referee stays open and the clipboard is unchanged. clipboard managers may retain copies."];
            result(@"copied");
        } else ExportReview(text,format,target,self.window,^BOOL{
            return [weakSelf.store isCurrentRound];
        },result);
    } else if ([type isEqual:@"backup"]) [self backup:data[@"draft"]];
    else if ([type isEqual:@"import"]) [self importDraft];
    else if ([type isEqual:@"validated"]) [self replace:data[@"draft"]];
    else if ([type isEqual:@"checkpoint-preview"]) [self showDraftCheckpoint:data];
    else if ([type isEqual:@"restore"]) {
        if(self.unsaved) {
            [self call:@"notify" value:@"save your current changes before restoring."];return;
        }
        NSDictionary *version=[self.store previewVersion:data[@"id"]][@"draft"];
        if(!version) {
            [self call:@"notify" value:@"that checkpoint is no longer available for this round."];return;
        }
        [self replace:version];
    }
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    self.ready = NO;
    self.window.title = @"workspace interrupted · reopen for last saved draft";
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    return !self.unsaved || [self confirm:@"close with unsaved edits?" detail:@"save a backup in settings first to keep your changes." action:@"discard unsaved edits"];
}

- (void)windowDidBecomeKey:(NSNotification *)note {
    if (self.ready) [self call:@"configured" value:self.assistant.providerLabel];
}

- (void)windowWillClose:(NSNotification *)note {
    [self.web.configuration.userContentController removeScriptMessageHandlerForName:@"review"];
    self.assistanceGeneration++;
    self.web = nil;
    self.store = nil;
    if (self.onClose) self.onClose();
}
@end
