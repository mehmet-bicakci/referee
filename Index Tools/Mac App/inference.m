#import "inference.h"

static const NSUInteger responseLimit = 8 * 1024 * 1024;
static NSString *const signIn = @"check your chatgpt account and plan permission. if the session expired, sign in again.";

static NSDictionary *object(NSData *data) {
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [json isKindOfClass:NSDictionary.class] ? json : nil;
}

static NSString *planError(NSInteger status, NSDictionary *event) {
    NSDictionary *response = event[@"response"];
    id details = [response isKindOfClass:NSDictionary.class] ? response[@"error"] : event[@"error"];
    id code = [details isKindOfClass:NSDictionary.class] ? details[@"code"] : event[@"code"];
    if ([code isEqual:@"subscription_sharing_usage_limit_exceeded"])
        return @"plan usage limit reached. check usage in chatgpt settings before trying again.";
    if ([code isEqual:@"subscription_sharing_user_not_eligible"])
        return @"chatgpt plan usage is unavailable for this account or workspace.";
    if ([code isEqual:@"subscription_sharing_unsupported_capability"])
        return @"the plan does not support this request. check your selected model and input.";
    if ([code isEqual:@"subscription_sharing_usage_unavailable"] ||
        [code isEqual:@"subscription_sharing_user_unavailable"] || status >= 500)
        return @"chatgpt plan access is temporarily unavailable. try again later.";
    if (status == 401 || [code isEqual:@"token_expired"] || [code isEqual:@"subscription_sharing_invalid_user"])
        return signIn;
    if (status == 403) return @"access restricted. check chatgpt workspace policy and app permissions.";
    if (status == 429) return @"request limit reached. check chatgpt usage and retry later.";
    if (status == 400 || status == 413) return @"request rejected. check the model or shorten the supplied text.";
    if (status == 404) return @"refresh your chatgpt model list and select an available model.";
    return @"chatgpt could not complete the request.";
}

static NSArray *visibleModels(NSData *data) {
    id rows = object(data)[@"models"];
    if (![rows isKindOfClass:NSArray.class]) return nil;
    NSMutableArray *models = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:NSDictionary.class] || ![row[@"visibility"] isEqual:@"list"]) continue;
        NSString *slug = row[@"slug"], *title = row[@"display_name"];
        if (![slug isKindOfClass:NSString.class] || !slug.length || [seen containsObject:slug]) continue;
        [seen addObject:slug];
        if (![title isKindOfClass:NSString.class] || !title.length) title = slug;
        [models addObject:@{@"slug": slug, @"display_name": title}];
    }
    return models;
}

@interface PlanRequest : NSObject <NSURLSessionDataDelegate>
@property(copy) void (^completion)(id, NSString *);
@property BOOL streaming;
@property NSInteger status;
@property NSUInteger received;
@property(strong) NSMutableData *buffer;
@property(strong) NSMutableData *event;
@property(strong) NSMutableString *output;
@property(copy) NSString *failure;
@property BOOL completed;
@end

@implementation PlanRequest

- (instancetype)init {
    if ((self = [super init])) {
        _buffer = [NSMutableData data];
        _event = [NSMutableData data];
        _output = [NSMutableString string];
    }
    return self;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    self.failure = @"chatgpt redirected the request. the connection was stopped.";
    completionHandler(nil);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))reply {
    self.status = [(NSHTTPURLResponse *)response statusCode];
    if (response.expectedContentLength > (int64_t)responseLimit) self.failure = @"chatgpt response exceeded the size limit.";
    reply(self.failure ? NSURLSessionResponseCancel : NSURLSessionResponseAllow);
}

- (void)consumeEvent {
    if (!self.event.length) return;
    NSDictionary *payload = object(self.event);
    [self.event setLength:0];
    id type = payload[@"type"];
    if (![type isKindOfClass:NSString.class]) {
        self.failure = @"invalid chatgpt stream event.";
    } else if ([type isEqual:@"response.output_text.delta"]) {
        id delta = payload[@"delta"];
        if ([delta isKindOfClass:NSString.class]) [self.output appendString:delta];
        else self.failure = @"invalid text in chatgpt stream.";
    } else if ([type isEqual:@"response.completed"]) {
        self.completed = YES;
    } else if ([type isEqual:@"response.failed"] || [type isEqual:@"error"]) {
        self.failure = planError(self.status, payload);
    } else if ([type isEqual:@"response.incomplete"]) {
        self.failure = @"chatgpt returned an incomplete answer. try a smaller request.";
    }
}

// Split only on wire delimiters. A network chunk can end inside a UTF-8 character.
- (void)consumeStream:(NSData *)data {
    const uint8_t *bytes = data.bytes;
    NSUInteger start = 0;
    for (NSUInteger i = 0; i < data.length; i++) {
        if (bytes[i] != '\n') continue;
        [self.buffer appendBytes:bytes + start length:i - start];
        start = i + 1;
        const uint8_t *line = self.buffer.bytes;
        NSUInteger n = self.buffer.length;
        if (n && line[n - 1] == '\r') n--;
        if (n == 0) {
            [self consumeEvent];
            if (self.failure || self.completed) return;
        } else if (n >= 5 && !memcmp(line, "data:", 5)) {
            NSUInteger offset = n > 5 && line[5] == ' ' ? 6 : 5;
            if (self.event.length) [self.event appendBytes:"\n" length:1];
            [self.event appendBytes:line + offset length:n - offset];
        }
        [self.buffer setLength:0];
    }
    if (start < data.length) [self.buffer appendBytes:bytes + start length:data.length - start];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (self.failure || self.completed) return;
    if (data.length > responseLimit - self.received) {
        self.failure = @"chatgpt response exceeded the size limit.";
    } else {
        self.received += data.length;
        if (self.streaming && self.status == 200) [self consumeStream:data];
        else [self.buffer appendData:data];
    }
    if (self.failure || self.completed) [task cancel];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    [session finishTasksAndInvalidate];
    id result = nil;
    NSString *failure = self.failure;
    if (!failure && self.status && self.status != 200) {
        failure = [NSString stringWithFormat:@"%@ (http %ld)", planError(self.status, object(self.buffer)), (long)self.status];
    } else if (!failure && error && !self.completed) {
        failure = error.code == NSURLErrorTimedOut ? @"chatgpt timed out. try again later." :
            @"chatgpt connection interrupted. check your network and try again.";
    } else if (!failure && self.streaming) {
        if (!self.completed) failure = @"chatgpt stream ended before completion. try again.";
        else if (![self.output stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
            failure = @"chatgpt completed the request without returning text.";
        else result = [self.output copy];
    } else if (!failure) {
        NSArray *models = visibleModels(self.buffer);
        if (!models.count) failure = @"no visible chatgpt models. check your account and plan access.";
        else result = models;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ self.completion(result, failure); });
}
@end

static void startPlanRequest(NSString *token, NSDictionary *body, void (^completion)(id, NSString *)) {
    if (!token.length || [token rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, signIn); });
        return;
    }
    NSString *url = body ? @"https://api.openai.com/v1/responses" : @"https://api.openai.com/v1/models";
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    if (body) {
        request.HTTPMethod = @"POST";
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
        if (!request.HTTPBody) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, @"could not encode the supplied text."); });
            return;
        }
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [request setValue:@"text/event-stream" forHTTPHeaderField:@"Accept"];
    }
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCache = nil;
    config.HTTPCookieStorage = nil;
    config.URLCredentialStorage = nil;
    config.timeoutIntervalForResource = body ? 180 : 30;
    PlanRequest *delegate = [PlanRequest new];
    delegate.streaming = body != nil;
    delegate.completion = completion;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];
    [[session dataTaskWithRequest:request] resume];
}

void ListPlanModels(NSString *token, void (^completion)(NSArray<NSDictionary *> *, NSString *)) {
    startPlanRequest(token, nil, completion);
}

void RunPlanModel(NSString *token, NSString *model, NSString *instructions, NSString *text,
                  void (^completion)(NSString *, NSString *)) {
    if (!model.length || !text.length) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, @"select a model and supply text."); });
        return;
    }
    startPlanRequest(token, @{@"model":model, @"instructions":instructions ?: @"",
                              @"input":@[@{@"role":@"user", @"content":text}],
                              @"store":@NO, @"stream":@YES}, completion);
}
