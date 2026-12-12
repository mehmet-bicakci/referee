#import "workspace.h"
#import "reader.h"
#import "drafts.h"
#import "report.h"
#import "evidence.h"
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
    if (![note isKindOfClass:NSDictionary.class] || [note[@"reviewState"] isEqual:@"na"]) return nil;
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
    if (![@[@"local",@"cloud"] containsObject:privacy] || ![privacy isEqual:data[@"privacy"]] ||
        ![@[@"guide",@"translate-only",@"translate",@"polish",@"synthesize"] containsObject:mode] ||
        ![mode isEqual:data[@"policy"]] || ![permissions isKindOfClass:NSDictionary.class] ||
        permissions[mode] != (__bridge id)kCFBooleanTrue || !validPolicyDate(string(draft[@"checked"])) ||
        ![string(draft[@"policySource"]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return nil;
    NSString *language = string(draft[@"language"]);
    if (![@[@"guide",@"polish"] containsObject:mode] && ![language isEqual:data[@"language"]]) return nil;
    NSString *text = string(data[@"text"]);
    id context = nil;
    if ([mode isEqual:@"guide"]) {
        if (![scope isEqual:@"guide"]) return nil;
    } else if ([scope isEqual:@"assessment"]) {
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

@end

@implementation ReviewWorkspace
- (instancetype)initWithRoot:(NSURL *)root row:(NSDictionary *)row assistant:(ReviewAssistant *)assistant {
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    NSRect frame = NSMakeRect(0,0,MIN(1450,screen.size.width-40),MIN(940,screen.size.height-80));
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    self = [super initWithWindow:window];
    if (!self) return nil;
    _row = row;
    _assistant = assistant;
    _store = [[ReviewDraftStore alloc] initWithRoot:root key:row[@"workflow"][@"review_key"]];
    NSError *error = nil;
    _draft = [_store loadDraft:&error];
    if (!_draft) {
        [NSApp presentError:error];
        return nil;
    }
    window.title = @"referee · review workspace";
    window.delegate = self;
    window.releasedWhenClosed = NO;
    window.contentMinSize = NSMakeSize(890,510);
    [window center];
    NSSplitView *split = [[NSSplitView alloc] initWithFrame:window.contentView.bounds];
    split.vertical = YES;
    split.dividerStyle = NSSplitViewDividerStyleThin;
    split.autoresizingMask = NSViewWidthSizable|NSViewHeightSizable;
    _reader = [[ReviewReader alloc] initWithRoot:root sources:row[@"sources"]];
    [_reader restorePaths:_draft[@"attachments"] ?: @[]];
    __weak ReviewWorkspace *weak = self;
    _reader.onDocument = ^{ [weak scan]; };
    _reader.onChange = ^{ [weak persist:weak.draft sequence:@0]; };
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config.userContentController addScriptMessageHandler:self name:@"review"];
    _web = [[WKWebView alloc] initWithFrame:NSMakeRect(0,0,500,frame.size.height) configuration:config];
    _web.navigationDelegate = self;
    [split addArrangedSubview:_web];
    [split addArrangedSubview:_reader];
    [window.contentView addSubview:split];
    [split setPosition:floor(frame.size.width*0.48) ofDividerAtIndex:0];
    NSString *html = resource(@"workspace",@"html");
    html = [html stringByReplacingOccurrencesOfString:@"/*methods*/" withString:resource(@"methods",@"js")];
    html = [html stringByReplacingOccurrencesOfString:@"/*review-plan*/" withString:resource(@"review-plan",@"js")];
    html = [html stringByReplacingOccurrencesOfString:@"/*workspace*/" withString:resource(@"workspace",@"js")];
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

- (void)start {
    self.reader.externalAllowed = NO;
    NSMutableDictionary *session = [self.draft mutableCopy];
    session[@"privacy"] = @"strict";
    session[@"permissions"] = @{};
    session[@"external"] = @NO;
    session[@"policy"] = @"off";
    self.draft = session;
    self.ready = YES;
    NSString *title = string(self.row[@"title"]);
    NSString *identifier = string(self.row[@"id"]);
    NSString *venue = string(self.row[@"venue"]);
    NSString *meta = [@[identifier, venue.lowercaseString] componentsJoinedByString:identifier.length && venue.length ? @"  ·  " : @""];
    [self call:@"start" value:@{@"title":title.length ? title.lowercaseString : (identifier.length ? identifier : @"referee · review workspace"),
        @"meta":meta,@"draft":self.draft,@"exists":@(self.draft.count>0),
        @"history":self.store.history,@"provider":self.assistant.providerLabel}];
    [self scan];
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
    NSError *error = nil;
    self.draft = next;
    BOOL ok = [self.store saveDraft:next error:&error];
    self.unsaved = !ok;
    self.window.documentEdited = !ok;
    [self call:@"saved" value:@{@"sequence":sequence,@"history":self.store.history,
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
    NSDictionary *data = @{@"native":@1,@"review_key":self.row[@"workflow"][@"review_key"],@"draft":copy};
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

- (void)replace:(NSDictionary *)next {
    if (!next || self.unsaved || ![self confirm:@"restore this draft?" detail:@"this replaces your current workspace notes and reports. save an independent backup first." action:@"restore"]) return;
    self.reader.externalAllowed = NO;
    [self.reader restorePaths:next[@"attachments"] ?: @[]];
    [self.store checkpointBeforeNextSave];
    if ([self persist:next sequence:@0]) {
        self.ready = NO;
        [self start];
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
        if ([@1 isEqual:data[@"native"]] && [data[@"draft"] isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *next = [data[@"draft"] mutableCopy];
            // Imported paths are untrusted. Keep the current user-selected files.
            next[@"attachments"] = self.reader.extraPaths;
            next[@"policy"] = @"off";
            [self call:@"validateImport" value:next];
            return;
        }
        NSDictionary *fields = data[@"fields"];
        if (validBrowserWorkbook(data, bytes.length)) {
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
        if ([@YES isEqual:data[@"checkpoint"]]) [self.store checkpointBeforeNextSave];
        [self persist:data[@"draft"] sequence:data[@"sequence"]];
    } else if ([type isEqual:@"bookmark"]) {
        NSDictionary *mark = [self.reader currentBookmark];
        [self call:@"bookmarkResult" value:@{@"id":string(data[@"id"]),@"mark":mark ?: NSNull.null}];
    } else if ([type isEqual:@"open-bookmark"]) {
        __weak ReviewWorkspace *weak = self;
        [self.reader openBookmark:data[@"mark"] completion:^(NSString *message){
            [weak call:@"notify" value:message];
        }];
    }
    else if ([type isEqual:@"find"]) [self.reader findTerm:string(data[@"term"])];
    else if ([type isEqual:@"page"]) [self.reader showPage:[data[@"number"] unsignedIntegerValue]];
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
              ([mode isEqual:@"local"] && [action isEqual:@"local"]) ||
              ([mode isEqual:@"cloud"] && [@[@"api",@"plan"] containsObject:action]))) return;
        [self.assistant connect:data[@"action"] window:self.window completion:^(NSString *message) {
            [self call:@"configured" value:self.assistant.providerLabel];
            [self call:@"notify" value:message];
        }];
    } else if ([type isEqual:@"request"]) {
        NSString *requestID = string(data[@"requestID"]);
        NSDictionary *payload = (self.unsaved || ![self.assistant.providerLabel isEqual:data[@"provider"]]) ?
            nil : authorizedAssistance(self.draft,data);
        if (!payload || !requestID.length) {
            [self call:@"answer" value:@{@"requestID":requestID,@"error":@"check the saved assessment, audience and journal permissions before requesting assistance."}];
            return;
        }
        NSString *usedProvider = self.assistant.providerLabel;
        [self.assistant request:payload window:self.window completion:^(NSString *output, NSString *error) {
            [self call:@"answer" value:@{@"requestID":requestID,@"provider":usedProvider,@"output":output ?: @"",@"error":error ?: @""}];
        }];
    } else if ([type isEqual:@"export"]) {
        if ([data[@"format"] isEqual:@"copy"]) {
            NSPasteboard *board = NSPasteboard.generalPasteboard;
            [board prepareForNewContentsWithOptions:NSPasteboardContentsCurrentHostOnly];
            if (![board setString:data[@"text"] forType:NSPasteboardTypeString]) {
                [self call:@"notify" value:@"could not copy the report."];
                return;
            }
            [board setData:NSData.data forType:@"org.nspasteboard.ConcealedType"];
            NSInteger change = board.changeCount;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if (board.changeCount == change) [board clearContents];
            });
            [self call:@"notify" value:@"copied on this mac. clears in one minute if referee stays open and the clipboard is unchanged. clipboard managers may retain copies."];
        } else ExportReview(data[@"text"],data[@"format"],data[@"audience"],self.window);
    } else if ([type isEqual:@"backup"]) [self backup:data[@"draft"]];
    else if ([type isEqual:@"import"]) [self importDraft];
    else if ([type isEqual:@"validated"]) [self replace:data[@"draft"]];
    else if ([type isEqual:@"restore"]) [self replace:[self.store version:data[@"id"]]];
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
    self.web = nil;
    if (self.onClose) self.onClose();
}
@end
