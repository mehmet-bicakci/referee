#import <Foundation/Foundation.h>
#import <PDFKit/PDFKit.h>

static NSString *boundedText(NSString *value, NSUInteger size) {
    return value.length > size ? [value substringToIndex:size] : (value ?: @"");
}

int main(void) {
    @autoreleasepool {
        NSData *input = NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile;
        id paths = [NSJSONSerialization JSONObjectWithData:input options:0 error:NULL];
        if (![paths isKindOfClass:NSArray.class]) return 1;
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        for (id path in paths) @autoreleasepool {
            if (![path isKindOfClass:NSString.class]) return 1;
            PDFDocument *document = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:path]];
            BOOL readable = document && ![document isLocked];
            NSMutableArray *pages = [NSMutableArray array];
            NSString *title = @"";
            if (readable) {
                id value = document.documentAttributes[PDFDocumentTitleAttribute];
                if ([value isKindOfClass:NSString.class]) title = boundedText(value, 400);
                for (NSUInteger page = 0; page < MIN(document.pageCount, 3); page++) {
                    [pages addObject:boundedText([document pageAtIndex:page].string, 5500)];
                }
            }
            result[path] = @{@"title": title, @"pages": pages, @"readable": @(readable)};
        }
        NSData *output = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
        if (!output) return 1;
        [NSFileHandle.fileHandleWithStandardOutput writeData:output];
        return 0;
    }
}
