// The runner substitutes only the archive locator and visible application launch.
// Exercise real AppKit controls, with a synthetic list and no active inbox or model.
#import "dashboard-fixture.m"
#import "review-layout.h"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation ReviewAssistant
@end
@implementation ReviewWorkspace
@end
@implementation ReviewKeptPDFs
@end
#pragma clang diagnostic pop
NSString *ReviewDraftKey(NSDictionary *d){return @"";}
static NSDictionary *review(NSString *status,NSString *id,NSString *title,NSString *venue,NSNumber *year,NSString *due){
    return @{@"workflow":@{@"state":status,@"review_key":id,@"due_date":due},@"title":title,@"id":id,@"venue":venue,@"year":year,@"notes":@"do not search"};
}
@interface Fixture : PeerReview
@property NSUInteger intakeCalls;
@end
@implementation Fixture
- (void)reload {
    self.snapshotReady = YES;
    self.indexData = @{@"rows":@[
       review(@"completed",@"z-123",@"Mélange",@"Nordic Academy",@2025,@""),
       review(@"open",@"a1",@"Mélange",@"Nordic Quarterly",@2026,@""),
       review(@"needs_confirmation",@"b1",@"Case study",@"Academy",@2025,@""),
       review(@"open",@"c1",@"Mélange",@"Academy",@2024,@"2026-03-20"),
       review(@"open",@"e1",@"Multi cohort",@"Academy",@2022,@"2026-01-21")
    ]};
    [self showRows];
}
- (void)runIntake:(NSString *)mode arguments:(NSArray *)arguments { self.intakeCalls++; }
@end
static int checks;
#define VERIFY(condition) do {if (!(condition)){fprintf(stderr,"failed at line %d\n",__LINE__);return 1;}checks++;} while(0)
int main(){
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        VERIFY([reviewTitle(@{@"title":@"RNA and DNA"}) isEqual:@"RNA and DNA"]);
        NSSplitView *demoSplit=[[NSSplitView alloc]initWithFrame:NSMakeRect(0,0,1100,700)];
        demoSplit.vertical=YES;
        demoSplit.arrangesAllSubviews=NO;
        NSView *paper=[[NSView alloc]initWithFrame:NSMakeRect(0,0,500,700)];
        NSView *reviewPane=[[NSView alloc]initWithFrame:paper.frame];
        [demoSplit addArrangedSubview:paper];
        [demoSplit addArrangedSubview:reviewPane];
        [demoSplit adjustSubviews];
        setReviewLayout(demoSplit,paper,@"review",@"left");
        [demoSplit layoutSubtreeIfNeeded];
        VERIFY(paper.frame.origin.x < reviewPane.frame.origin.x);
        setReviewLayout(demoSplit,paper,@"reading",@"right");
        [demoSplit layoutSubtreeIfNeeded];
        VERIFY(paper.frame.origin.x > reviewPane.frame.origin.x && paper.frame.size.width > reviewPane.frame.size.width);
        setReviewLayout(demoSplit,paper,@"report",@"left");
        [demoSplit layoutSubtreeIfNeeded];
        VERIFY(paper.frame.origin.x < reviewPane.frame.origin.x && paper.frame.size.width < reviewPane.frame.size.width);
        Fixture *setup = [Fixture new];
        [setup applicationDidFinishLaunching:[NSNotification notificationWithName:NSApplicationDidFinishLaunchingNotification object:NSApp]];
        VERIFY(!setup.root && !setup.timer && !setup.assistant && !setup.indexData && !setup.intakeCalls);
        VERIFY([setup.diagnosticSummary containsString:@"no archive selected"]);
        [setup.window.contentView layoutSubtreeIfNeeded];
        NSView *body = setup.window.contentView.subviews.firstObject;
        VERIFY(body && NSContainsRect(setup.window.contentView.bounds, body.frame));
        VERIFY(![setup validateMenuItem:[NSApp.mainMenu itemAtIndex:1].submenu.itemArray.lastObject]);
        NSFileManager *files = NSFileManager.defaultManager;
        VERIFY([files createDirectoryAtPath:@"index tools/source" withIntermediateDirectories:YES attributes:nil error:nil]);
        NSString *marker = @"index tools/referee-3.txt";
        NSString *workbook = @"index tools/source/reviewer_helper.html";
        NSData *validMarker = [@"referee-public-3\n" dataUsingEncoding:NSUTF8StringEncoding];
        VERIFY(!archiveURL());
        VERIFY([files createFileAtPath:workbook contents:validMarker attributes:nil]);
        VERIFY(!archiveURL());
        VERIFY([files createSymbolicLinkAtPath:marker withDestinationPath:@"source/reviewer_helper.html" error:nil]);
        VERIFY(!archiveURL());
        VERIFY([files removeItemAtPath:marker error:nil]);
        VERIFY([files createFileAtPath:marker contents:[@"referee-public-3\nextra" dataUsingEncoding:NSUTF8StringEncoding] attributes:nil]);
        VERIFY(!archiveURL());
        VERIFY([files removeItemAtPath:marker error:nil]);
        VERIFY([files createFileAtPath:marker contents:validMarker attributes:nil]);
        VERIFY([files removeItemAtPath:workbook error:nil]);
        VERIFY(!archiveURL());
        VERIFY([files createSymbolicLinkAtPath:workbook withDestinationPath:@"../referee-3.txt" error:nil]);
        VERIFY(!archiveURL());
        NSURL *chosen = [NSURL fileURLWithPath:files.currentDirectoryPath isDirectory:YES];
        [setup openChosenArchive:chosen];
        VERIFY(!setup.root && !setup.timer && !setup.intakeCalls && setup.feedback.stringValue.length);
        VERIFY([files removeItemAtPath:workbook error:nil]);
        VERIFY([files createFileAtPath:workbook contents:[@"<html></html>" dataUsingEncoding:NSUTF8StringEncoding] attributes:nil]);
        VERIFY(archiveURL() != nil);
        VERIFY([files moveItemAtPath:@"index tools/source" toPath:@"index tools/fictional" error:nil]);
        VERIFY([files createSymbolicLinkAtPath:@"index tools/source" withDestinationPath:@"fictional" error:nil]);
        VERIFY(!archiveURL());
        VERIFY([files removeItemAtPath:@"index tools/source" error:nil]);
        VERIFY([files moveItemAtPath:@"index tools/fictional" toPath:@"index tools/source" error:nil]);
        VERIFY(archiveURL() != nil);
        [setup openChosenArchive:chosen];
        [setup openChosenArchive:chosen];
        VERIFY(setup.intakeCalls == 1 && setup.rows.count == 3 && setup.timer.isValid);
        VERIFY(setup.search.window == setup.window && !body.window);
        [setup applicationWillTerminate:[NSNotification notificationWithName:NSApplicationWillTerminateNotification object:NSApp]];
        VERIFY(!setup.timer.isValid && !setup.scopedArchiveAccess);
        Fixture *ui = [Fixture new];
        [ui applicationDidFinishLaunching:[NSNotification notificationWithName:NSApplicationDidFinishLaunchingNotification object:NSApp]];
        [ui.timer invalidate];
        VERIFY([ui.root.path isEqual:NSFileManager.defaultManager.currentDirectoryPath]);
        VERIFY(ui.intakeCalls == 1 && ui.assistant);
        NSString *diagnostics = ui.diagnosticSummary;
        VERIFY([diagnostics containsString:@"status, calendar and index agree"]);
        VERIFY(![diagnostics containsString:ui.root.path] && ![diagnostics containsString:@"Mélange"] &&
               ![diagnostics containsString:@"Nordic"] && ![diagnostics containsString:@"2026"]);
        ui.inboxPending = @[@{@"name": @"private.pdf", @"token": @"private-key"}];
        VERIFY([diagnostics isEqual:ui.diagnosticSummary]);
        VERIFY(ui.rows.count==3);
        VERIFY([ui.selected[@"id"] isEqual:@"e1"]);
        VERIFY([ui.rows.lastObject[@"id"] isEqual:@"a1"]);
        VERIFY([ui.resultCount.stringValue isEqual:@"3 reviews"]);
        ui.search.stringValue=@"  nordic  MELANGE 2026  ";
        [ui controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:ui.search]];
        VERIFY([ui.resultCount.stringValue isEqual:@"1 of 3"]);
        VERIFY(!ui.selected && !ui.resumeButton.enabled && !ui.submitButton.enabled && !ui.editButton.enabled);
        VERIFY([ui control:ui.search textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)]);
        VERIFY([ui.selected[@"id"] isEqual:@"a1"]);
        ui.filter.selectedSegment=3;
        ui.search.stringValue=@"melange";
        [ui showRows];
        VERIFY([ui.resultCount.stringValue isEqual:@"3 of 5"]);
        VERIFY([ui.selected[@"id"] isEqual:@"a1"]);
        VERIFY([ui.rows.firstObject[@"id"] isEqual:@"c1"]);
        [ui.table selectRowIndexes:[NSIndexSet indexSetWithIndex:2] byExtendingSelection:NO];
        [ui updateControls];
        VERIFY([ui.selected[@"id"] isEqual:@"z-123"]);
        VERIFY([ui.editButton.title isEqual:@"reopen round…"] && ui.submitButton.hidden && !ui.submitButton.enabled);
        ui.search.stringValue=@"Z-12 ACADEMY";
        [ui showRows];
        VERIFY([ui.selected[@"id"] isEqual:@"z-123"]);
        ui.search.stringValue=@"do not search";
        [ui showRows];
        VERIFY(ui.rows.count==0 && !ui.emptyList.hidden && !ui.resumeButton.enabled);
        ui.search.stringValue=@"";
        [ui showRows];
        VERIFY(ui.rows.count==5 && !ui.selected);
        [ui.table selectRowIndexes:[NSIndexSet indexSetWithIndex:3] byExtendingSelection:NO];
        [ui updateControls];
        VERIFY([ui.selected[@"id"] isEqual:@"b1"]);
        VERIFY([ui.editButton.title isEqual:@"mark open…"] && !ui.submitButton.hidden && ui.submitButton.enabled);
        ui.filter.selectedSegment=1;[ui showRows];
        VERIFY([ui.selected[@"id"] isEqual:@"b1"] && ui.rows.count==1);
        ui.filter.selectedSegment=2;[ui showRows];
        VERIFY([ui.selected[@"id"] isEqual:@"z-123"] && ui.rows.count==1);
        ui.filter.selectedSegment=0;[ui showRows];
        ui.reconnectArchiveButton.hidden=NO;
        ui.inboxButton.title=@"inbox · 123";
        [ui.window setContentSize:NSMakeSize(710,520)];
        [ui.window.contentView layoutSubtreeIfNeeded];
        VERIFY(NSWidth(ui.search.frame)>=150 && ui.search.window==ui.window);
        VERIFY(NSWidth(ui.inboxButton.superview.frame)<=658 && ui.inboxButton.window==ui.window && ui.reconnectArchiveButton.window==ui.window);

        for(NSView *v in ui.inboxButton.superview.subviews) {
            VERIFY(NSMinX(v.frame)>=0 && NSMaxX(v.frame)<=658.0 && !v.hidden);
        }
        VERIFY(ui.reconnectArchiveButton.window == ui.window);
        VERIFY(ui.search.maximumRecents == 0);
        VERIFY(![ui validateMenuItem:[NSApp.mainMenu itemAtIndex:1].submenu.itemArray.lastObject]);
        VERIFY([ui validateMenuItem:[NSMenuItem new]]);
        [ui.window makeFirstResponder:ui.search];
        [ui.search selectText:nil];
        id editor = ui.search.currentEditor;
        VERIFY(editor != nil);
        [(NSTextView *)editor insertText:@"melange" replacementRange:NSMakeRange(NSNotFound,0)];
        VERIFY(ui.rows.count==2);
        VERIFY(!ui.selected);
        [editor doCommandBySelector:@selector(moveDown:)];
        VERIFY([ui.selected[@"id"] isEqual:@"c1"]);
        VERIFY(ui.window.firstResponder == ui.table);
        [ui.window makeFirstResponder:ui.search];[ui.search selectText:nil];
        [ui.search.currentEditor doCommandBySelector:@selector(insertNewline:)];
        VERIFY(ui.window.firstResponder == ui.table);

        NSMutableArray *many=[NSMutableArray array];
        for(NSUInteger i=0;i<10000;i++)
            [many addObject:review(i%4==0?@"open":@"completed",[NSString stringWithFormat:@"A-%lu",(unsigned long)i],i%10?@"Learning":@"Mélange",@"Nordic Academy",@2025,@"2026-03-20")];
        ui.indexData=@{@"rows":many};
        ui.filter.selectedSegment=3;
        ui.search.stringValue=@"melange nordic 2025";
        NSDate *t=NSDate.date;
        [ui showRows];
        fprintf(stderr, "synthetic 10000 rows → %lu results, %.3f seconds\n", (unsigned long)ui.rows.count,-t.timeIntervalSinceNow);
        VERIFY(ui.rows.count==1000);
        VERIFY([diagnostics isEqual:ui.diagnosticSummary]);
        ui.indexData=nil;[ui showRows];
        VERIFY([ui.diagnosticSummary containsString:@"out of sync"]);
        ui.snapshotReady = NO;
        VERIFY([ui.diagnosticSummary containsString:@"unavailable or inconsistent"]);
        VERIFY(ui.rows.count==0 && !ui.emptyList.hidden && !ui.resumeButton.enabled);
        fprintf(stderr,"passed %d dashboard checks\n",checks);
    }
}
