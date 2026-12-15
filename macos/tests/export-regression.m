#import "report.h"
#import <PDFKit/PDFKit.h>
static NSUInteger count=0;
#define CHECK(b) do{if (!(b)){fprintf(stderr,"export assertion failed at line %d\n",__LINE__);return 1;} count++;}while(0)
int main(int argc, const char *argv[]) {
 @autoreleasepool {
    if(argc!=2)return 2;
    [NSApplication sharedApplication];
    NSURL *root=[NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
    CHECK([root.lastPathComponent hasPrefix:@"referee-export-test."]);
    NSString *exact=@"Strengths\n1. The fictional study reports an estimate of −0.23.\n\nMajor comments\n1. Clarify why 24 classrooms were included.\n\nMinor comments\n1. Check the word Ölçüm and the printed confidence interval.\n\nPrepared by a human reviewer.";
    NSMutableString *longText=[exact mutableCopy];
    for(NSUInteger i=0;i<100;i++)
        [longText appendFormat:@"\n\n%lu. Provide the full confidence interval for the fictional estimate.",(unsigned long)(i+1)];
    [longText appendString:@"\n\nLast paragraph of the fictional report."];
    CHECK(!ReviewExportData(@"", @"pdf", NULL));
    CHECK(!ReviewExportData(@"dummy", @"html", NULL));
    NSData *txt=ReviewExportData(exact, @"txt", NULL);
    CHECK([[[NSString alloc]initWithData:txt encoding:NSUTF8StringEncoding] isEqual:exact]);
    NSError *issue=nil;
    NSData *docx=ReviewExportData(exact, @"docx", &issue);
    if(!docx.length)fprintf(stderr,"docx: %s\n",issue.localizedDescription.UTF8String);
    CHECK([docx writeToURL:[root URLByAppendingPathComponent:@"synthetic.docx"] atomically:YES]);
    NSData *data=ReviewExportData(longText, @"pdf", NULL);
    CHECK([data writeToURL:[root URLByAppendingPathComponent:@"synthetic.pdf"] atomically:YES]);
    PDFDocument *pdf=[[PDFDocument alloc]initWithData:data];
    CHECK(pdf.pageCount>=4);
    CHECK([pdf.string containsString:@"Major comments"]&&[pdf.string containsString:@"24 classrooms"]);
    CHECK([pdf.string containsString:@"Last paragraph of the fictional report"]);
    CHECK(![pdf.documentAttributes[PDFDocumentAuthorAttribute] length]);
    CHECK(![pdf.documentAttributes[PDFDocumentCreatorAttribute] length]);
    printf("%lu native export checks passed\n",(unsigned long)count);
    return 0;
 }
}
