#import "report-import.h"
#import <PDFKit/PDFKit.h>

static NSString *trim(NSString *value) {
    return [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
}

@interface ReviewReportXML : NSObject <NSXMLParserDelegate>
@property NSMutableString *text;
@property BOOL inside;
@end
@implementation ReviewReportXML
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)name namespaceURI:(NSString *)ns qualifiedName:(NSString *)qn attributes:(NSDictionary *)attrs {
    if([name isEqual:@"w:t"]||[name isEqual:@"t"])self.inside=YES;
    else if([name isEqual:@"w:tab"]||[name isEqual:@"tab"])[self.text appendString:@"\t"];
    else if([name isEqual:@"w:br"]||[name isEqual:@"br"])[self.text appendString:@"\n"];
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)text {
    if(self.inside)[self.text appendString:text];
    if(self.text.length>70000)[parser abortParsing];
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)name namespaceURI:(NSString *)ns qualifiedName:(NSString *)qn {
    if([name isEqual:@"w:t"]||[name isEqual:@"t"])self.inside=NO;
    if([name isEqual:@"w:p"]||[name isEqual:@"p"])[self.text appendString:@"\n\n"];
}
@end
static NSString *docx(NSURL *url){
    NSTask *task=[NSTask new];NSPipe *output=[NSPipe pipe];
    task.executableURL=[NSURL fileURLWithPath:@"/usr/bin/unzip"];
    task.arguments=@[@"-p",url.path,@"word/document.xml"];
    task.standardOutput=output;task.standardError=NSFileHandle.fileHandleWithNullDevice;
    if(![task launchAndReturnError:nil])return nil;
    NSMutableData *xml=[NSMutableData data];
    NSFileHandle *stream=output.fileHandleForReading;
    for(;;){
        NSData *bytes=[stream readDataOfLength:65536];if(!bytes.length)break;
        [xml appendData:bytes];
        if(xml.length>2*1024*1024){[task terminate];break;}
    }
    [stream closeFile];[task waitUntilExit];
    if(task.terminationStatus || !xml.length || xml.length>2*1024*1024)return nil;
    // WordprocessingML has no legitimate DTD; reject before parsing.
    NSString *markup=[[NSString alloc] initWithData:xml encoding:NSUTF8StringEncoding];
    if(!markup || [markup rangeOfString:@"<!DOCTYPE" options:NSCaseInsensitiveSearch].location!=NSNotFound)return nil;
    NSXMLParser *parser=[[NSXMLParser alloc] initWithData:xml];
    ReviewReportXML *reader=[ReviewReportXML new];reader.text=[NSMutableString string];
    parser.delegate=reader;parser.shouldResolveExternalEntities=NO;
    return [parser parse] ? reader.text : nil;
}
static NSString *heading(NSString *line){
    NSString *low=trim([line lowercaseString]);
    low=[low stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"#*_: \t"]];
    if(low.length>100)return nil;
    if([low hasPrefix:@"confidential comments"]||[low hasPrefix:@"confidential note"]||[low isEqual:@"confidential"]||[@[@"comments to the editor",@"editor comments",@"editor only",@"comments for the editor",
       @"comments to editor",@"only for the editor",@"recommendation",@"reviewer recommendation"] containsObject:low])return @"editor";
    if([@[@"private notes",@"reviewer notes",@"internal notes"] containsObject:low])return @"private";
    if([@[@"comments to authors",@"comments to the authors",@"comments for authors",@"comments for the authors",
       @"author comments",@"authors",@"for authors"] containsObject:low])return @"authors";
    if([@[@"strengths",@"strength",@"positive aspects"] containsObject:low])return @"strength";
    if([@[@"major points",@"major comments",@"major issues",@"major concerns",@"major revisions",@"major"] containsObject:low])return @"major";
    if([@[@"minor points",@"minor comments",@"minor issues",@"minor concerns",@"minor revisions",@"minor"] containsObject:low])return @"minor";
    return nil;
}
NSDictionary *ReviewImportRead(NSURL *url, NSString *choice){
    NSNumber *size=nil,*regular=nil;
    [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    [url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
    if(![regular boolValue] || !size.unsignedLongLongValue || size.unsignedLongLongValue>16*1024*1024)
        return @{@"error":@"choose a report file smaller than 16 MB."};
    NSString *ext=url.pathExtension.lowercaseString;
    NSMutableArray *pages=[NSMutableArray array];
    if([ext isEqual:@"pdf"]){
        PDFDocument *pdf=[[PDFDocument alloc] initWithURL:url];
        if(pdf.isLocked||pdf.pageCount>60)return @{@"error":@"use an unlocked PDF of at most 60 pages, or its text or Word version."};
        NSUInteger total=0;
        for(NSUInteger i=0;i<pdf.pageCount;i++){
            NSString *pageText=[pdf pageAtIndex:i].string ?: @"";
            total+=pageText.length;
            if(total>60000)return @{@"error":@"split this longer report into smaller files."};
            [pages addObject:pageText];
        }
    } else if([ext isEqual:@"docx"]){
        NSString *text=docx(url);if(text)[pages addObject:text];
    } else if([@[@"txt",@"md",@"markdown"] containsObject:ext]){
        NSData *bytes=[NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil];
        NSString *text=bytes.length<=300000?[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding]:nil;
        if(!text && bytes.length>=2 && bytes.length<=300000) {
            const unsigned char *p=bytes.bytes;
            if((p[0]==0xff&&p[1]==0xfe)||(p[0]==0xfe&&p[1]==0xff))text=[[NSString alloc] initWithData:bytes encoding:NSUTF16StringEncoding];
        }
        if(text)[pages addObject:text];
    }
    NSMutableArray *items=[NSMutableArray array];
    __block NSString *section=@"report text",*route=[choice isEqual:@"editor"]?@"editor":@"private";
    __block BOOL canAuthor=[choice isEqual:@"author"];
    __block NSMutableString *block=[NSMutableString string];
    __block NSUInteger page=0,chars=0,blankPages=0;
    void (^flush)(void)=^{
        NSString *content=trim(block);[block setString:@""];
        if(!content.length)return;
        NSString *ident=[NSString stringWithFormat:@"R%lu",(unsigned long)(items.count+1)];
        [items addObject:@{@"id":ident,@"text":content,@"title":section,@"route":route,
            @"canAuthor":@(canAuthor),@"page":@([ext isEqual:@"pdf"]?page:0)}];
    };
    for(NSString *text in pages){
        page++;chars+=text.length;if(!trim(text).length)blankPages++;
        if(chars>60000)return @{@"error":@"the report is too long to import safely. split it into smaller files."};
        for(NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){
            NSString *clean=trim(line),*remainder=nil;
            if(clean.length>4 && [clean hasPrefix:@"**"] && [clean hasSuffix:@"**"]){
                NSString *inner=[clean substringWithRange:NSMakeRange(2,clean.length-4)];
                if(heading([[inner componentsSeparatedByString:@":"] firstObject]))clean=inner;
            }
            NSString *prefix=clean;
            NSRange colon=[clean rangeOfString:@":"];
            if(colon.location!=NSNotFound && colon.location<75){
                prefix=[clean substringToIndex:colon.location];remainder=trim([clean substringFromIndex:NSMaxRange(colon)]);
            }
            NSString *h=heading(prefix);
            if(h){
                flush();section=prefix.length?prefix:@"report section";
                if([h isEqual:@"editor"]||[h isEqual:@"private"]){canAuthor=NO;route=h;}
                else if([h isEqual:@"authors"] && ![choice isEqual:@"editor"]){canAuthor=YES;route=@"private";}
                else if(canAuthor){route=h;}
                if(remainder.length)[block appendString:remainder];
            } else if(!clean.length){flush();}
            else{if(block.length)[block appendString:@"\n"];[block appendString:line];}
        }
        flush();
        if(items.count>90)return @{@"error":@"this report has too many sections for one import. split it into smaller files."};
    }
    if(!items.count)return @{@"error":@"no readable report text was found. scanned PDFs need a text or Word version."};
    return @{@"items":items,@"file":url.lastPathComponent ?: @"report",@"blank":@([ext isEqual:@"pdf"]?blankPages:0)};
}
