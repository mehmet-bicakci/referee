#import "localmodel.h"

typedef void (^ModelChoice)(NSString *model, NSString *error);
static NSString *const starterModel = @"qwen3:1.7b";

@interface LocalModelTransport : NSObject <NSURLSessionTaskDelegate>
@end
@implementation LocalModelTransport
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}
@end

// Only these three Ollama management operations are used. No review data is accepted.
static NSURLSessionDataTask *localAPI(NSString *operation, NSDictionary *body, void (^reply)(NSDictionary *json)) {
    NSURL *url = [NSURL URLWithString:[@"http://127.0.0.1:11434/api/" stringByAppendingString:operation]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    if (body) {
        request.HTTPMethod = @"POST";
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCache = nil;
    config.HTTPCookieStorage = nil;
    config.URLCredentialStorage = nil;
    config.connectionProxyDictionary = @{};
    config.timeoutIntervalForResource = [operation isEqual:@"pull"] ? 1200 : 7;
    config.timeoutIntervalForRequest = config.timeoutIntervalForResource;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config
        delegate:[LocalModelTransport new] delegateQueue:NSOperationQueue.mainQueue];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSDictionary *json = nil;
        if (!error && [response isKindOfClass:NSHTTPURLResponse.class] &&
            [(NSHTTPURLResponse *)response statusCode] == 200 && [response.URL isEqual:url] && data.length) {
            id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([value isKindOfClass:NSDictionary.class] && !value[@"error"]) json = value;
        }
        reply(json);
    }];
    [task resume];
    [session finishTasksAndInvalidate];
    return task;
}

static BOOL validLocalName(NSString *name) {
    return [name isKindOfClass:NSString.class] && name.length && name.length <= 256 &&
        ![name.lowercaseString containsString:@"cloud"] &&
        [name rangeOfString:@"^[A-Za-z0-9][A-Za-z0-9._:/-]*\\z" options:NSRegularExpressionSearch].location == 0;
}

static BOOL localMetadata(NSDictionary *info) {
    return [info isKindOfClass:NSDictionary.class] && !info[@"remote_host"] && !info[@"remote_model"];
}

void CheckLocalModel(NSString *model, void (^completion)(NSString *)) {
    if (!validLocalName(model)) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(@"choose a local ollama model."); });
        return;
    }
    localAPI(@"show", @{@"model":model}, ^(NSDictionary *info) {
        NSArray *capabilities = info[@"capabilities"];
        if (!info) completion(@"unable to verify the local model. check ollama and select a model again.");
        else if (!localMetadata(info)) completion(@"remote models are unavailable in local mode.");
        else if (![capabilities isKindOfClass:NSArray.class] || ![capabilities containsObject:@"completion"])
            completion(@"this model does not advertise text generation. choose another model or update ollama.");
        else completion(nil);
    });
}

static void availableModels(NSArray *tags, void (^done)(NSArray *names)) {
    NSMutableOrderedSet *candidates = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *entry in tags) {
        if (!localMetadata(entry)) continue;
        NSString *name = entry[@"name"] ?: entry[@"model"];
        if (validLocalName(name) && (!entry[@"model"] || [entry[@"model"] isEqual:name]))
            [candidates addObject:name];
    }
    // Local aliases can refer to remote models. Inspect each candidate before listing it.
    dispatch_group_t group = dispatch_group_create();
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *name in candidates) {
        dispatch_group_enter(group);
        CheckLocalModel(name, ^(NSString *error) {
            if (!error) [names addObject:name];
            dispatch_group_leave(group);
        });
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        done([names sortedArrayUsingSelector:@selector(localizedStandardCompare:)]);
    });
}

static void offerStarter(NSWindow *window, ModelChoice completion) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"download a local multilingual model?";
    alert.informativeText = @"no compatible local model was verified. ollama can download qwen3:1.7b (about 1.4 gb) from its registry. the download request contains only the model name and download settings. check translations and edits against your original text.";
    [alert addButtonWithTitle:@"cancel"];
    [alert addButtonWithTitle:@"download model"];
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
        if (result != NSAlertSecondButtonReturn) { completion(nil, @"download cancelled."); return; }
        NSAlert *progress = [NSAlert new];
        progress.messageText = @"downloading qwen3:1.7b";
        progress.informativeText = @"the app will wait up to 20 minutes. ollama may continue downloading if you stop waiting.";
        [progress addButtonWithTitle:@"stop waiting"];
        NSProgressIndicator *bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0,0,290,18)];
        bar.indeterminate = YES;
        [bar startAnimation:nil];
        progress.accessoryView = bar;
        __block BOOL finished = NO;
        NSURLSessionDataTask *task = localAPI(@"pull", @{@"model":starterModel, @"stream":@NO}, ^(NSDictionary *info) {
            if (finished) return;
            finished = YES;
            [window endSheet:progress.window];
            if (![info[@"status"] isEqual:@"success"]) {
                completion(nil, @"download incomplete. check disk space, network and ollama, then retry.");
                return;
            }
            CheckLocalModel(starterModel, ^(NSString *error) { completion(error ? nil : starterModel, error); });
        });
        [progress beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
            if (finished) return;
            finished = YES;
            [task cancel];
            completion(nil, @"stopped waiting. check installed models again when ready.");
        }];
    }];
}

static void chooseModel(NSWindow *window, NSArray *names, ModelChoice completion) {
    if (!names.count) { offerStarter(window, completion); return; }
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"choose a local model";
    alert.informativeText = @"ollama reports these text models as local. for offline use, disable cloud features in ollama.";
    NSPopUpButton *picker = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,320,28) pullsDown:NO];
    [picker addItemsWithTitles:names];
    alert.accessoryView = picker;
    [alert addButtonWithTitle:@"use model"];
    [alert addButtonWithTitle:@"cancel"];
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
        if (result != NSAlertFirstButtonReturn) { completion(nil, @"model selection cancelled."); return; }
        NSString *selected = picker.titleOfSelectedItem;
        CheckLocalModel(selected, ^(NSString *error) { completion(error ? nil : selected, error); });
    }];
}

static void discoverModels(NSWindow *window, int retries, ModelChoice completion) {
    localAPI(@"tags", nil, ^(NSDictionary *info) {
        if ([info[@"models"] isKindOfClass:NSArray.class]) {
            availableModels(info[@"models"], ^(NSArray *names) { chooseModel(window, names, completion); });
            return;
        }
        if (retries > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                discoverModels(window, retries - 1, completion);
            });
            return;
        }
        NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
        NSURL *app = nil;
        for (NSURL *folder in [NSFileManager.defaultManager URLsForDirectory:NSApplicationDirectory
                                                                  inDomains:NSUserDomainMask | NSLocalDomainMask]) {
            NSURL *candidate = [folder URLByAppendingPathComponent:@"Ollama.app" isDirectory:YES];
            if ([NSBundle bundleWithURL:candidate].executableURL) { app = candidate; break; }
        }
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"ollama is unavailable";
        alert.informativeText = @"start ollama on this mac, then retry. the local connection uses 127.0.0.1:11434.";
        [alert addButtonWithTitle:@"retry"];
        [alert addButtonWithTitle:@"cancel"];
        [alert addButtonWithTitle:app ? @"launch ollama" : @"open official download page"];
        [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
            if (result == NSAlertFirstButtonReturn) { discoverModels(window, 0, completion); return; }
            if (result != NSAlertThirdButtonReturn) { completion(nil, @"setup cancelled."); return; }
            if (app) {
                if (![workspace openURL:app]) { completion(nil, @"could not launch ollama."); return; }
                discoverModels(window, 5, completion);
            } else {
                if (![workspace openURL:[NSURL URLWithString:@"https://ollama.com/download/mac"]]) {
                    completion(nil, @"open https://ollama.com/download/mac to install ollama.");
                    return;
                }
                completion(nil, @"install and start ollama, then choose a local model again.");
            }
        }];
    });
}

void PickLocalModel(NSWindow *window, ModelChoice completion) {
    discoverModels(window, 0, completion);
}
