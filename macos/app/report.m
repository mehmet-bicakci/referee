#import "report.h"
#import <CoreText/CoreText.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSData *reviewPDF(NSAttributedString *report) {
    CGRect page = CGRectMake(0, 0, 595, 842);
    NSMutableData *data = [NSMutableData data];
    CGDataConsumerRef consumer = CGDataConsumerCreateWithCFData((__bridge CFMutableDataRef)data);
    if (!consumer) return nil;
    NSDictionary *properties = @{(__bridge NSString *)kCGPDFContextAuthor:@"",
                                 (__bridge NSString *)kCGPDFContextCreator:@"",
                                 (__bridge NSString *)kCGPDFContextTitle:@""};
    CGContextRef context = CGPDFContextCreate(consumer, &page, (__bridge CFDictionaryRef)properties);
    CGDataConsumerRelease(consumer);
    if (!context) return nil;

    CGPathRef area = CGPathCreateWithRect(CGRectInset(page, 62, 62), NULL);
    CTFramesetterRef layout = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)report);
    CFIndex offset = 0;
    while (offset < (CFIndex)report.length) {
        CTFrameRef frame = CTFramesetterCreateFrame(layout, CFRangeMake(offset, 0), area, NULL);
        if (!frame) break;
        CFRange visible = CTFrameGetVisibleStringRange(frame);
        if (visible.length == 0 || visible.location != offset) {
            CFRelease(frame);
            break;
        }
        CGPDFContextBeginPage(context, NULL);
        CGContextSetTextMatrix(context, CGAffineTransformIdentity);
        CTFrameDraw(frame, context);
        CGPDFContextEndPage(context);
        offset += visible.length;
        CFRelease(frame);
    }
    CFRelease(layout);
    CGPathRelease(area);
    CGPDFContextClose(context);
    CGContextRelease(context);
    return offset == (CFIndex)report.length ? data : nil;
}

NSData *ReviewExportData(NSString *text, NSString *format, NSError **error) {
    if (![text isKindOfClass:NSString.class] || !text.length) return nil;
    if ([format isEqual:@"txt"]) return [text dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3;
    style.alignment = NSTextAlignmentNatural;
    NSFont *font = [NSFont fontWithName:@"Times New Roman" size:12] ?: [NSFont systemFontOfSize:12];
    NSMutableAttributedString *report = [[NSMutableAttributedString alloc] initWithString:text
        attributes:@{NSFontAttributeName:font, NSParagraphStyleAttributeName:style}];
    // Style only the known standalone headings. Never add, rewrite or remove
    // approved text, or supply case titles, names or private source data.
    NSSet *headings = [NSSet setWithArray:@[@"Strengths",@"Major comments",@"Minor comments",@"Confidential comments to the editor"]];
    NSFont *bold = [NSFont fontWithName:@"Times New Roman Bold" size:13] ?: [NSFont boldSystemFontOfSize:13];
    NSMutableParagraphStyle *headingStyle = [style mutableCopy];
    headingStyle.paragraphSpacingBefore = 8;
    headingStyle.paragraphSpacing = 4;
    [text enumerateSubstringsInRange:NSMakeRange(0,text.length) options:NSStringEnumerationByLines
        usingBlock:^(NSString *line, NSRange range, NSRange enclosing, BOOL *stop) {
            if (![headings containsObject:line]) return;
            BOOL start=range.location==0;
            BOOL afterBlank=range.location>=2 && [text characterAtIndex:range.location-1]==0x0A &&
                [text characterAtIndex:range.location-2]==0x0A;
            if (!start && !afterBlank) return;
            [report addAttributes:@{NSFontAttributeName:bold,NSParagraphStyleAttributeName:headingStyle} range:range];
        }];
    if ([format isEqual:@"pdf"]) return reviewPDF(report);
    if (![format isEqual:@"docx"]) return nil;
    return [report dataFromRange:NSMakeRange(0, report.length)
             documentAttributes:@{NSDocumentTypeDocumentAttribute:NSOfficeOpenXMLTextDocumentType,
                                  NSAuthorDocumentAttribute:@"", NSCompanyDocumentAttribute:@""}
                          error:error];
}

static void reportError(NSWindow *window, NSString *detail) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"could not export this report";
    alert.informativeText = detail;
    [alert beginSheetModalForWindow:window completionHandler:nil];
}

void ExportReview(NSString *text, NSString *format, NSString *audience, NSWindow *window,
                  BOOL (^stillCurrent)(void), void (^completion)(NSString *status)) {
    if (![@[@"author", @"editor"] containsObject:audience] ||
        ![@[@"docx", @"pdf", @"txt"] containsObject:format] ||
        ![text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
        reportError(window, @"check the audience, export format and report text.");
        completion(@"failed");
        return;
    }
    NSString *approved = [text copy];
    BOOL confidential = [audience isEqual:@"editor"];
    NSSavePanel *panel = [NSSavePanel savePanel];
    NSString *title = confidential ? @"confidential comments to the editor" : @"comments to the authors";
    NSString *neutralName = [title stringByAppendingPathExtension:format];
    panel.message = [title stringByAppendingString:@" · keep the filename anonymous. inspect document properties again after editing."];
    panel.nameFieldStringValue = neutralName;
    panel.allowedContentTypes = @[[UTType typeWithFilenameExtension:format]];
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK) { completion(@"cancelled"); return; }
        if (![panel.URL.lastPathComponent isEqual:neutralName]) {
            NSAlert *prompt = [NSAlert new];
            prompt.messageText = @"check the custom filename";
            prompt.informativeText = [@"check for names, initials, institution or account details before saving. file name · " stringByAppendingString:panel.URL.lastPathComponent];
            [prompt addButtonWithTitle:@"cancel"];
            [prompt addButtonWithTitle:@"use checked name"];
            if ([prompt runModal] != NSAlertSecondButtonReturn) { completion(@"cancelled"); return; }
        }
        if (!stillCurrent()) {
            reportError(window, @"the review round changed while the save dialog was open. reopen and check the report.");
            completion(@"failed");
            return;
        }
        NSError *error = nil;
        NSData *data = ReviewExportData(approved, format, &error);
        if (!data.length || ![data writeToURL:panel.URL options:NSDataWritingAtomic error:&error]) {
            reportError(window, error.localizedDescription ?: @"the report could not be rendered in full.");
            completion(@"failed");
        } else completion(@"saved");
    }];
}
