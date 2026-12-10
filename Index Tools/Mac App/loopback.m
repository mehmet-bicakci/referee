#import "loopback.h"
#import <arpa/inet.h>
#import <fcntl.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

typedef void (^LoopbackCompletion)(NSString *, NSString *, NSString *);

// Read a single small HTTP request on a worker thread. A browser may preconnect
// without sending headers, so one idle connection must not block other requests.
static NSDictionary *readCallback(int fd, NSString *host) {
    NSMutableData *data = [NSMutableData data];
    NSData *separator = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 4;
    struct pollfd waiter = {.fd = fd, .events = POLLIN};
    NSRange end = NSMakeRange(NSNotFound, 0);
    while (data.length < 16384) {
        int remaining = (int)((deadline - NSProcessInfo.processInfo.systemUptime) * 1000);
        if (remaining <= 0 || poll(&waiter, 1, remaining) <= 0) return nil;
        char buffer[2048];
        ssize_t size = recv(fd, buffer, sizeof(buffer), MSG_DONTWAIT);
        if (size <= 0) return nil;
        [data appendBytes:buffer length:(NSUInteger)size];
        end = [data rangeOfData:separator options:0 range:NSMakeRange(0, data.length)];
        if (end.location != NSNotFound) break;
    }
    if (end.location == NSNotFound || end.location > 16384) return nil;
    NSString *header = [[NSString alloc] initWithBytes:data.bytes length:end.location encoding:NSASCIIStringEncoding];
    NSArray<NSString *> *lines = [header componentsSeparatedByString:@"\r\n"];
    NSArray<NSString *> *request = [lines.firstObject componentsSeparatedByString:@" "];
    if (request.count != 3 || ![request[0] isEqual:@"GET"] ||
        ![request[1] hasPrefix:@"/auth/callback?"] || [request[1] containsString:@"#"] ||
        !([request[2] isEqual:@"HTTP/1.1"] || [request[2] isEqual:@"HTTP/1.0"])) return nil;

    BOOL foundHost = NO;
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = lines[i];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound || !colon.location ||
            [line rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
        NSString *name = [line substringToIndex:colon.location];
        if ([name rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet].location != NSNotFound) return nil;
        if ([name caseInsensitiveCompare:@"host"] != NSOrderedSame) continue;
        NSString *value = [[line substringFromIndex:NSMaxRange(colon)]
                           stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (foundHost || ![value isEqual:host]) return nil;
        foundHost = YES;
    }
    if (!foundHost) return nil;
    NSString *target = [request[1] stringByReplacingOccurrencesOfString:@"+" withString:@"%20"];
    NSURLComponents *url = [NSURLComponents componentsWithString:target encodingInvalidCharacters:NO];
    NSMutableDictionary *params = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in url.queryItems) {
        if (![@[@"state", @"code", @"client_id", @"error"] containsObject:item.name]) continue;
        if (params[item.name] || !item.value.length ||
            [item.value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
        params[item.name] = item.value;
    }
    return params;
}

static void respond(int fd, BOOL accepted) {
    NSString *status = accepted ? @"200 OK" : @"400 Bad Request";
    NSString *body = accepted ? @"Return to Referee to check your sign-in. You can close this tab."
                              : @"Invalid sign-in callback. Return to Referee.";
    NSString *message = [NSString stringWithFormat:
        @"HTTP/1.1 %@\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\n"
         "Referrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: %lu\r\n\r\n%@",
        status, (unsigned long)[body lengthOfBytesUsingEncoding:NSUTF8StringEncoding], body];
    NSData *bytes = [message dataUsingEncoding:NSUTF8StringEncoding];
    send(fd, bytes.bytes, bytes.length, MSG_DONTWAIT);
    close(fd);
}

@implementation ReviewLoopback {
    dispatch_source_t _listener;
    LoopbackCompletion _completion;
    NSObject *_attempt;
    NSUInteger _connections;
}

- (void)cancel {
    if (_listener) dispatch_source_cancel(_listener);
    _listener = nil;
    _completion = nil;
    _attempt = nil;
}

- (void)dealloc {
    if (_listener) dispatch_source_cancel(_listener);
}

- (void)finish:(NSDictionary *)parameters error:(NSString *)error {
    LoopbackCompletion callback = _completion;
    [self cancel];
    if (callback) callback(error ? nil : parameters[@"code"], error ? nil : parameters[@"client_id"], error);
}

- (NSString *)startWithState:(NSString *)state completion:(LoopbackCompletion)completion {
    [self cancel];
    if (!state.length || !completion) return nil;
    int server = socket(AF_INET, SOCK_STREAM, 0);
    if (server < 0) return nil;
    struct sockaddr_in local = {.sin_len = sizeof(local), .sin_family = AF_INET,
                                .sin_addr.s_addr = htonl(INADDR_LOOPBACK), .sin_port = 0};
    socklen_t length = sizeof(local);
    if (fcntl(server, F_SETFD, FD_CLOEXEC) < 0 || fcntl(server, F_SETFL, O_NONBLOCK) < 0 ||
        bind(server, (struct sockaddr *)&local, length) < 0 || listen(server, 8) < 0 ||
        getsockname(server, (struct sockaddr *)&local, &length) < 0) {
        close(server);
        return nil;
    }
    NSString *host = [NSString stringWithFormat:@"127.0.0.1:%u", ntohs(local.sin_port)];
    NSString *expectedState = [state copy];
    _completion = [completion copy];
    NSObject *attempt = _attempt = [NSObject new];
    __weak ReviewLoopback *weakSelf = self;
    _listener = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, server, 0, dispatch_get_main_queue());
    dispatch_source_set_cancel_handler(_listener, ^{ close(server); });
    dispatch_source_set_event_handler(_listener, ^{
        ReviewLoopback *owner = weakSelf;
        if (!owner || owner->_attempt != attempt) return;
        struct sockaddr_in remote = {0};
        socklen_t size = sizeof(remote);
        int fd = accept(server, (struct sockaddr *)&remote, &size);
        if (fd < 0) return;
        int enabled = 1;
        if (remote.sin_addr.s_addr != htonl(INADDR_LOOPBACK) || owner->_connections >= 8 ||
            fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) < 0) {
            close(fd);
            return;
        }
        owner->_connections++;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *params = readCallback(fd, host);
            dispatch_async(dispatch_get_main_queue(), ^{
                ReviewLoopback *active = weakSelf;
                if (active) active->_connections--;
                BOOL valid = active && active->_attempt == attempt && [params[@"state"] isEqual:expectedState] &&
                             (params[@"code"] || params[@"error"]);
                respond(fd, valid);
                if (!valid) return;
                NSString *error = nil;
                if (params[@"error"]) error = [params[@"error"] isEqual:@"access_denied"]
                    ? @"sign-in was declined." : @"authorization failed. try signing in again.";
                [active finish:params error:error];
            });
        });
    });
    dispatch_resume(_listener);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        ReviewLoopback *active = weakSelf;
        if (active && active->_attempt == attempt) [active finish:nil error:@"sign-in timed out. try again."];
    });
    return [NSString stringWithFormat:@"http://%@/auth/callback", host];
}
@end
