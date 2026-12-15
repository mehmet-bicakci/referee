// Use the in-process WebKit DOM for deterministic controls and a mock native
// bridge. No archive, PDF, clipboard, provider or transmission is available.
#import <WebKit/WebKit.h>
static NSString *contents(NSString *path){
    NSString *s=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if(!s.length)exit(2);
    return s;
}
int main(int argc, const char** argv){
    @autoreleasepool {
        if(argc!=3)return 2;
        [NSApplication sharedApplication];
        NSString *base=@(argv[1]);
        NSString *html=contents([base stringByAppendingPathComponent:@"workspace.html"]);
        for(NSString *name in @[@"methods",@"review-tools",@"workspace",@"sessions",@"annotations",@"revisions",@"consistency",@"report-edits",@"journal-forms"]){
            NSString *marker=[NSString stringWithFormat:@"/*%@*/",name];
            NSString *js=contents([base stringByAppendingPathComponent:[name stringByAppendingString:@".js"]]);
            if([name isEqual:@"methods"])js=[@"window.events=[];window.webkit={messageHandlers:{review:{postMessage(o){events.push(JSON.parse(JSON.stringify(o)))}}}};" stringByAppendingString:js];
            html=[html stringByReplacingOccurrencesOfString:marker withString:js];
        }
        CGFloat width=[NSProcessInfo.processInfo.environment[@"REFEREE_TEST_WEB_WIDTH"] doubleValue];
        if(width<300||width>1200)width=460;
        WebView *web=[[WebView alloc] initWithFrame:NSMakeRect(0,0,width,840) frameName:nil groupName:nil];
        [web.mainFrame loadHTMLString:html baseURL:nil];
        NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:8];
        while(deadline.timeIntervalSinceNow>0){
            [[NSRunLoop mainRunLoop]runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
            if([[web stringByEvaluatingJavaScriptFromString:@"String(typeof start==='function' && events.length>0)"] isEqual:@"true"])break;
        }
        NSString *output=[web stringByEvaluatingJavaScriptFromString:contents(@(argv[2]))];
        NSLog(@"workspace results: %@",output);
        return [output hasPrefix:@"PASS"]?0:1;
    }
}
