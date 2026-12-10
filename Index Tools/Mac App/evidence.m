#import "evidence.h"
#import <PDFKit/PDFKit.h>

static NSRegularExpression *pattern(NSString *source) {
    return [NSRegularExpression regularExpressionWithPattern:source
        options:NSRegularExpressionCaseInsensitive error:NULL];
}

static BOOL validLink(NSString *text) {
    if (!text.length || text.length > 2048) return NO;
    NSURL *url = [NSURL URLWithString:text encodingInvalidCharacters:NO];
    return [url.scheme.lowercaseString isEqualToString:@"https"] && url.host.length &&
        !url.user && !url.password;
}

static NSString *linkInPassage(PDFPage *page, NSString *text, NSRange range,
                               NSRegularExpression *links) {
    // Keep literal links intact. A line break can split a long URL, so never
    // construct a destination by joining words or substituting a search URL.
    NSTextCheckingResult *match = [links firstMatchInString:text options:0 range:range];
    if (match && (NSMaxRange(match.range) < NSMaxRange(range) || NSMaxRange(range) == text.length)) {
        NSString *candidate = [text substringWithRange:match.range];
        NSCharacterSet *trailing = [NSCharacterSet characterSetWithCharactersInString:@".,;:!?"];
        candidate = [candidate stringByTrimmingCharactersInSet:trailing];
        if ([candidate hasSuffix:@")"] && ![candidate containsString:@"("])
            candidate = [candidate substringToIndex:candidate.length - 1];
        if (validLink(candidate)) return candidate;
    }
    // Papers also use clickable words with no visible address.
    if (!page.annotations.count) return nil;
    PDFSelection *selection = [page selectionForRange:range];
    for (PDFAnnotation *annotation in page.annotations) {
        if (![annotation.action isKindOfClass:PDFActionURL.class]) continue;
        NSString *address = ((PDFActionURL *)annotation.action).URL.absoluteString;
        if (!validLink(address)) continue;
        for (PDFSelection *line in selection.selectionsByLine)
            if (NSIntersectsRect(annotation.bounds, [line boundsForPage:page])) return address;
    }
    return nil;
}

NSArray *ReviewEvidence(NSString *absolutePDFPath) {
    if (!absolutePDFPath.isAbsolutePath) return @[];
    PDFDocument *document = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:absolutePDFPath]];
    if (!document || document.isLocked) return @[];
    NSArray *labels = @[@"preregistration", @"data and code", @"ethics",
                        @"supplements", @"analysis", @"open materials"];
    NSArray *terms = @[
        @"pre[-\\s]?register(?:ed|ing)?|pre[-\\s]?registration|(?:trial|study|protocol)\\s+registr(?:ation|y)|registered\\s+report|NCT\\d{8}|ISRCTN\\d+|PROSPERO|AsPredicted|(?:https://)?(?:www\\.)?(?:clinicaltrials\\.gov|aspredicted\\.org|isrctn\\.com|osf\\.io/registries)",
        @"(?:data(?:sets?)?|code|scripts?|software)(?:\\s+and\\s+(?:data|code|scripts?|software))?\\s+(?:availability|sharing|access|(?:are|is|were|was)\\s+(?:not\\s+)?(?:publicly\\s+)?available)|availability\\s+of\\s+(?:data|code)|open\\s+data|analysis\\s+(?:code|scripts?)|data\\s+repository|available\\s+(?:up)?on\\s+request",
        @"ethics?|ethical\\s+(?:approval|review|considerations)|institutional\\s+review\\s+board|IRB|informed\\s+consent|consent\\s+to\\s+participate",
        @"supplement(?:al|ary)?(?:\\s+(?:file|materials?|information|table|figure|appendix))?|supporting\\s+information|online\\s+appendix|appendices|appendix",
        @"(?:statistical|sensitivity|power|primary|secondary|data|exploratory|confirmatory|robustness)\\s+analys(?:is|es)|analytic(?:al)?\\s+(?:plan|strategy|approach)|analysis\\s+plan|missing\\s+data|robustness\\s+checks?",
        @"open\\s+(?:materials|science\\s+framework|practices)|materials\\s+(?:availability|are\\s+available)|availability\\s+of\\s+materials|(?:https://)?(?:www\\.)?(?:osf\\.io|zenodo\\.org|figshare\\.com|github\\.com|dataverse\\.harvard\\.edu|datadryad\\.org)"
    ];
    NSMutableArray *patterns = [NSMutableArray array];
    NSMutableArray *groups = [NSMutableArray array];
    for (NSString *term in terms) {
        [patterns addObject:pattern([NSString stringWithFormat:@"\\b(?:%@)\\b", term])];
        [groups addObject:[NSMutableArray array]];
    }
    NSRegularExpression *links = pattern(@"\\bhttps://[^\\s<>\"“”‘’\\[\\]]+");
    NSRegularExpression *spaces = pattern(@"\\s+");
    NSRegularExpression *boundary = pattern(@"[.!?]\\s+|\\n\\s*\\n");
    NSMutableSet *seen = [NSMutableSet set];
    for (NSUInteger i = 0; i < document.pageCount; i++) @autoreleasepool {
        PDFPage *page = [document pageAtIndex:i];
        NSString *text = page.string;
        if (!text.length) continue;
        for (NSUInteger k = 0; k < patterns.count; k++) {
            NSMutableArray *group = groups[k];
            if (group.count >= 5) continue;
            NSRegularExpression *rule = patterns[k];
            NSRange search = NSMakeRange(0, text.length);
            while (search.length) {
                NSTextCheckingResult *hit = [rule firstMatchInString:text options:0 range:search];
                if (!hit) break;
                NSRange line = [text lineRangeForRange:hit.range];
                NSUInteger start = line.location;
                if (hit.range.location - start > 42) start = hit.range.location;
                NSUInteger end = MIN(text.length, NSMaxRange(hit.range) + 145);
                NSRange after = NSMakeRange(NSMaxRange(hit.range), end - NSMaxRange(hit.range));
                NSTextCheckingResult *stop = [boundary firstMatchInString:text options:0 range:after];
                if (stop) end = NSMaxRange(stop.range);
                search = NSMakeRange(end, text.length - end);
                NSRange span = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(start, end - start)];
                NSString *passage = [text substringWithRange:span];
                NSString *snippet = [spaces stringByReplacingMatchesInString:passage options:0
                    range:NSMakeRange(0, passage.length) withTemplate:@" "];
                NSString *address = linkInPassage(page, text, NSMakeRange(hit.range.location, end - hit.range.location), links);
                snippet = [snippet stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                NSString *identity = address ?: [labels[k] stringByAppendingString:snippet.lowercaseString];
                if ([seen containsObject:identity]) continue;
                [seen addObject:identity];
                NSMutableDictionary *item = [@{@"label": labels[k], @"page": @(i + 1),
                                               @"snippet": snippet} mutableCopy];
                if (address) item[@"url"] = address;
                [group addObject:item];
                break;
            }
        }
    }
    NSMutableArray *items = [NSMutableArray array];
    for (NSArray *group in groups) [items addObjectsFromArray:group];
    return items;
}
