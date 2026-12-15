#import "evidence.h"
#import <NaturalLanguage/NaturalLanguage.h> // Word tokenization only; no embedding model.
#import <PDFKit/PDFKit.h>
#import <math.h>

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

static NSString *fold(NSString *text) {
    return [[text stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]] lowercaseString];
}

static NSString *flat(NSString *text) {
    NSRegularExpression *spaces=pattern(@"\\s+");
    return [[spaces stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0,text.length) withTemplate:@" "]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSSet<NSString *> *questionWords(NSString *value) {
    NSMutableSet *words=[NSMutableSet set];
    NLTokenizer *tokenizer=[[NLTokenizer alloc] initWithUnit:NLTokenUnitWord];
    tokenizer.string=fold(value);
    static NSSet *ignore; static dispatch_once_t once;
    dispatch_once(&once,^{ignore=[NSSet setWithArray:@[@"what",@"when",@"where",@"that",@"their",@"does",@"this",
        @"the",@"was",@"did",@"had",@"has",@"how",@"why",@"who",@"and",@"for",@"any",@"are",@"not",@"but",@"that",@"they",@"these",@"about",@"were",@"with",@"without",@"from",@"which",@"there",@"into",
        @"such",@"very",@"check",@"study",@"manuscript",@"paper",@"report",@"reported",@"described",
        @"results",@"information",@"presented",@"following",@"could",@"should",@"would",@"clearly"]] ;});
    NSString *text=tokenizer.string;
    [tokenizer enumerateTokensInRange:NSMakeRange(0,text.length) usingBlock:^(NSRange glyph,__unused NLTokenizerAttributes flags,__unused BOOL *stop){
        NSString *word=[text substringWithRange:glyph];
        if (word.length>=3 && ![ignore containsObject:word]) [words addObject:word];
    }];
    return words;
}

NSDictionary *ReviewEvidenceSnapshot(NSData *pdf) {
    PDFDocument *doc=[[PDFDocument alloc] initWithData:pdf];
    NSUInteger total=doc.pageCount;
    if(!doc || doc.isLocked || !total) {
        return @{@"status":doc.isLocked?@"locked":@"unreadable PDF",
            @"totalPages":@(total),@"pages":@0,@"readable":@0,@"extracted":@[],
            @"emptyPages":@[],@"trimmedPages":@[]};
    }
    NSUInteger pages=MIN(240,total);
    NSMutableArray *empty=[NSMutableArray array],*trimmed=[NSMutableArray array],*extracted=[NSMutableArray array];
    for(NSUInteger i=0;i<pages;i++) @autoreleasepool {
        NSString *raw=[doc pageAtIndex:i].string;
        if(raw.length>32000){
            [trimmed addObject:@(i+1)];
            raw=[raw substringWithRange:[raw rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,32000)]];
        }
        NSString *text=raw.length?flat(raw):@"";
        if(text.length)[extracted addObject:@{@"page":@(i+1),@"text":text}];
        else [empty addObject:@(i+1)];
    }
    return @{@"status":@"text layer only",@"totalPages":@(total),@"pages":@(pages),
        @"readable":@(extracted.count),@"emptyPages":empty,@"trimmedPages":trimmed,
        @"extracted":extracted,@"capped":@(total>pages)};
}

NSDictionary *ReviewSearchSnapshot(NSDictionary *snapshot, NSString *question, NSString *hint, NSString *phrase) {
    NSString *query=fold([NSString stringWithFormat:@"%@ %@ %@",question,hint,phrase]);
    NSMutableDictionary<NSString *,NSNumber *> *weights=[NSMutableDictionary dictionary];
    for(NSString *word in questionWords(hint)) weights[word]=@1;
    for(NSString *word in questionWords(question)) weights[word]=@2;
    for(NSString *word in questionWords(phrase)) weights[word]=@3;
    NSArray *synonyms=@[
      @[@"preregistration",@"pre-registration",@"preregistered",@"pre-registered",@"registered report",@"registered protocol",@"trial registration",@"registry"],
      @[@"ethics",@"consent",@"institutional review board",@"irb",@"ethics committee",@"approval"],
      @[@"missing data",@"multiple imputation",@"attrition",@"dropout",@"complete case",@"lost to follow"],
      @[@"sample size",@"power analysis",@"statistical power",@"precision",@"minimum detectable",@"recruitment"],
      @[@"randomization",@"randomisation",@"randomly assigned",@"randomized",@"randomised",@"individually randomized",@"allocation",@"cluster randomized",@"assignment",@"classroom-level assignment",@"at the classroom level"],
      @[@"clustering",@"cluster-robust",@"cluster robust",@"intraclass correlation",@"classroom correlation",@"standard errors",@"unit of allocation",@"unit of randomization",@"independent observations"],
      @[@"effect size",@"standardized mean difference",@"hedges",@"cohen",@"confidence interval",@"credible interval"],
      @[@"baseline",@"prior attainment",@"pretest",@"pre-test",@"covariate",@"adjusted for"],
      @[@"sensitivity",@"robustness",@"alternative specification",@"leave-one-out",@"sensitivity analysis"],
      @[@"inclusion criteria",@"eligibility",@"exclusion criteria",@"participants",@"sample selection",@"recruited"],
      @[@"data availability",@"data and code",@"code availability",@"repository",@"open data",@"analysis scripts",@"available on request"],
      @[@"fidelity",@"implementation",@"adherence",@"intervention delivery",@"compliance"],
      @[@"reliability",@"measurement invariance",@"internal consistency",@"omega",@"cronbach",@"measurement model",@"validity"],
      @[@"confounding",@"confounder",@"propensity",@"matching",@"selection bias",@"adjusted for"]
    ];
    NSMutableArray *expanded=[NSMutableArray array];
    for(NSArray *family in synonyms) {
        BOOL active=NO;
        for(NSString *term in family)if([query containsString:term]){active=YES;break;}
        if(active)for(NSString *term in family)[expanded addObject:term];
    }
    BOOL allocationQuery=[expanded containsObject:@"randomized"];
    NSRegularExpression *allocationClaim=allocationQuery?
        pattern(@"\\b(?:randomi[sz](?:ed|ation)|randomly assigned|allocated)\\b"):nil;
    NSRegularExpression *unit=allocationQuery?
        pattern(@"\\b(?:pupils?|students?|classrooms?|schools?|participants?|clusters?)\\b"):nil;
    NSMutableArray *hits=[NSMutableArray array];
    for(NSDictionary *page in snapshot[@"extracted"]) @autoreleasepool {
        NSString *text=page[@"text"];
        double best=0;
        NSString *passage=nil;
        for(NSUInteger start=0;start<text.length;start+=190) {
            NSRange range=[text rangeOfComposedCharacterSequencesForRange:NSMakeRange(start,MIN(400,text.length-start))];
            NSString *excerpt=[text substringWithRange:range],*folded=fold(excerpt);
            double score=0;
            NSSet *tokens=questionWords(excerpt);
            for(NSString *word in tokens) score += [weights[word] doubleValue];
            for(NSString *term in expanded) if([folded containsString:term]) score+=([term containsString:@" "]?1.8:1.55);
            if(allocationClaim && [allocationClaim numberOfMatchesInString:folded options:0 range:NSMakeRange(0,folded.length)] &&
               [unit numberOfMatchesInString:folded options:0 range:NSMakeRange(0,folded.length)])score+=1.75;
            if(phrase.length>=4 && [folded containsString:fold(phrase)])score+=7;
            if(score>best){best=score;passage=excerpt;}
        }
        if(best>=2.5 && passage.length)
            [hits addObject:[@{@"page":page[@"page"],@"text":passage,@"score":@(best)} mutableCopy]];
    }
    [hits sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b) {
        NSComparisonResult by=[b[@"score"] compare:a[@"score"]];
        return by==NSOrderedSame ? [a[@"page"] compare:b[@"page"]] : by;
    }];
    NSArray *matchedPages=[hits valueForKey:@"page"];
    if(hits.count>32)[hits removeObjectsInRange:NSMakeRange(32,hits.count-32)];
    if(hits.count>5)[hits removeObjectsInRange:NSMakeRange(5,hits.count-5)];
    NSMutableDictionary *result=[snapshot mutableCopy];
    [result removeObjectForKey:@"extracted"];
    result[@"leads"]=hits;result[@"matchedPages"]=matchedPages;
    return result;
}

NSDictionary *ReviewQuestionEvidence(NSData *pdf, NSString *question, NSString *hint, NSString *phrase) {
    // A precise, short search typed into either local scope should outrank
    // weaker hints. Without the phrase weight a single word can score below
    // the minimum threshold, even on a page containing that exact word.
    if (!hint.length && !phrase.length && question.length<=100 &&
        [question rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location==NSNotFound)
        phrase=question;
    return ReviewSearchSnapshot(ReviewEvidenceSnapshot(pdf),question,hint,phrase);
}
