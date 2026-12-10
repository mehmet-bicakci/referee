#import "plan.h"
#import "identity.h"
#import "inference.h"
#import "loopback.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>

static NSString *const issuer = @"https://auth.openai.com";
static NSString *const resource = @"https://api.openai.com/v1";
static NSString *const initialClient = @"dynamic_agent_client";
static NSString *const planScope = @"chatgpt.tokens.use.direct";
static NSString *const clientRecords = @"reviewPlanRegistrations";

static NSString *value(id object) {
    return [object isKindOfClass:NSString.class] ? object : @"";
}

static NSString *encode(NSData *data) {
    NSString *base = [data base64EncodedStringWithOptions:0];
    return [[[base stringByReplacingOccurrencesOfString:@"+" withString:@"-"]
        stringByReplacingOccurrencesOfString:@"/" withString:@"_"] stringByReplacingOccurrencesOfString:@"=" withString:@""];
}

static NSString *digest(NSString *string) {
    NSData *bytes = [string dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, hash);
    return encode([NSData dataWithBytes:hash length:sizeof(hash)]);
}

static NSString *randomString(void) {
    unsigned char bytes[32];
    if (SecRandomCopyBytes(kSecRandomDefault,sizeof(bytes),bytes) != errSecSuccess) return nil;
    return encode([NSData dataWithBytes:bytes length:sizeof(bytes)]);
}

static NSString *hostID(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *identifier = [defaults stringForKey:@"reviewPlanHost"];
    if (!identifier) {
        identifier = [@"urn:uuid:" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];
        [defaults setObject:identifier forKey:@"reviewPlanHost"];
    }
    return identifier;
}

static NSString *form(NSDictionary *fields) {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"];
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *key in fields) {
        NSString *encoded = [fields[key] stringByAddingPercentEncodingWithAllowedCharacters:allowed];
        [parts addObject:[NSString stringWithFormat:@"%@=%@",key,encoded]];
    }
    return [parts componentsJoinedByString:@"&"];
}

// Each registration has its own Keychain item. Defaults contain only display
// labels, opaque client IDs, and a digest for verifying returning identities.
static NSMutableDictionary *keychainQuery(NSString *client) {
    return [@{(id)kSecClass:(id)kSecClassGenericPassword,
        (id)kSecAttrService:@"local.peer-review-index.app.plan",
        (id)kSecAttrAccount:client} mutableCopy];
}

static NSDictionary *credentials(NSString *client) {
    NSMutableDictionary *query = keychainQuery(client);
    query[(id)kSecReturnData] = @YES;
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query,&result) != errSecSuccess) return nil;
    NSData *data = CFBridgingRelease(result);
    id stored = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [stored isKindOfClass:NSDictionary.class] ? stored : nil;
}

static BOOL remember(NSString *client, NSDictionary *tokens) {
    NSMutableDictionary *query = keychainQuery(client);
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:tokens options:0 error:nil];
    if (!bytes) return NO;
    NSDictionary *changes = @{(id)kSecValueData:bytes};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,(__bridge CFDictionaryRef)changes);
    if (status == errSecItemNotFound) {
        [query addEntriesFromDictionary:changes];
        query[(id)kSecAttrAccessible] = (id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
        status = SecItemAdd((__bridge CFDictionaryRef)query,NULL);
    }
    return status == errSecSuccess;
}

static NSDictionary *registrations(void) {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:clientRecords] ?: @{};
}

static NSString *pick(NSString *title, NSString *message, NSArray *items, NSString *selected) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = message;
    NSPopUpButton *menu = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,350,28) pullsDown:NO];
    for (NSDictionary *item in items) {
        NSMenuItem *entry = [[NSMenuItem alloc] initWithTitle:item[@"display_name"] action:nil keyEquivalent:@""];
        entry.representedObject = item[@"slug"];
        [menu.menu addItem:entry];
        if ([entry.representedObject isEqual:selected]) [menu selectItem:entry];
    }
    alert.accessoryView = menu;
    [alert addButtonWithTitle:@"continue"];
    [alert addButtonWithTitle:@"cancel"];
    return [alert runModal] == NSAlertFirstButtonReturn ? menu.selectedItem.representedObject : nil;
}

@interface ReviewPlan () <NSURLSessionTaskDelegate>
@property (copy) NSString *client;
@property (copy) NSString *model;
@property ReviewLoopback *listener;
@end

@implementation ReviewPlan
- (NSString *)accountLabel {
    return self.client ? registrations()[self.client][@"label"] : nil;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}

- (void)fetch:(NSString *)url fields:(NSDictionary *)fields completion:(void (^)(NSInteger,NSDictionary *))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    if (fields) {
        request.HTTPMethod = @"POST";
        request.HTTPBody = [form(fields) dataUsingEncoding:NSUTF8StringEncoding];
        [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    }
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCache = nil;
    config.HTTPCookieStorage = nil;
    config.URLCredentialStorage = nil;
    config.timeoutIntervalForResource = 35;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:NSOperationQueue.mainQueue];
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id payload = data.length && data.length < 1000000 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        completion(error ? 0 : [(NSHTTPURLResponse *)response statusCode],[payload isKindOfClass:NSDictionary.class] ? payload : @{});
    }] resume];
    [session finishTasksAndInvalidate];
}

- (void)exchange:(NSDictionary *)fields nonce:(NSString *)nonce previous:(NSDictionary *)old
      retryGrant:(void (^)(void))retryGrant
      completion:(void (^)(NSString *,NSString *))completion {
    NSString *client = fields[@"client_id"];
    [self fetch:[issuer stringByAppendingString:@"/api/accounts/oauth/token"] fields:fields completion:^(NSInteger status, NSDictionary *reply) {
        if (status != 200) {
            if (retryGrant && status == 400 && [value(reply[@"error"]) isEqual:@"invalid_grant"]) {
                retryGrant();
                return;
            }
            completion(nil,status ? @"chatgpt authorization failed. sign in again." : @"could not reach chatgpt. check your connection.");
            return;
        }
        NSString *access = value(reply[@"access_token"]);
        NSString *scopes = reply[@"scope"] ? value(reply[@"scope"]) : value(old[@"scope"]);
        NSArray *granted = [scopes componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (![granted containsObject:planScope] || ![granted containsObject:@"resource.invoke"]) {
            completion(nil,@"chatgpt plan usage was not granted. check eligibility and permissions.");return;
        }
        NSString *jwt = value(reply[@"id_token"]);
        NSString *refresh = reply[@"refresh_token"] ? value(reply[@"refresh_token"]) : value(old[@"refresh_token"]);
        if (!access.length || !refresh.length || (nonce && !jwt.length) ||
            ![value(reply[@"token_type"]).lowercaseString isEqual:@"bearer"] ||
            ![reply[@"expires_in"] isKindOfClass:NSNumber.class] || [reply[@"expires_in"] doubleValue]<=0) {
            completion(nil,@"incomplete authorization. please sign in again.");return;
        }
        void (^validated)(NSString *,NSString *) = ^(NSString *subject, NSString *error) {
            NSDictionary *registration = registrations()[client];
            if (error || !subject.length || (registration && ![registration[@"identity"] isEqual:digest(subject)])) {
                completion(nil,error ?: @"this account differs from the saved registration.");return;
            }
            NSDictionary *record = @{@"subject":subject,@"scope":scopes,@"access_token":access,@"refresh_token":refresh,
                @"id_token":jwt.length ? jwt : value(old[@"id_token"]),
                @"expires":@(NSDate.date.timeIntervalSince1970+[reply[@"expires_in"] doubleValue])};
            if (!remember(client,record)) {
                completion(nil,@"could not store the connection in macos keychain. check keychain access.");return;
            }
            if (!registration) {
                NSMutableDictionary *all = [registrations() mutableCopy];
                NSString *label = [NSString stringWithFormat:@"account %lu · %@",(unsigned long)all.count+1,[digest(client) substringToIndex:6]];
                all[client] = @{@"identity":digest(subject),@"label":label};
                [NSUserDefaults.standardUserDefaults setObject:all forKey:clientRecords];
            }
            completion(access,nil);
        };
        if (jwt.length) VerifyChatGPTIdentity(jwt,client,nonce,validated);
        else validated(value(old[@"subject"]),nil);
    }];
}

- (void)authorize:(NSString *)registration retryAllowed:(BOOL)retryAllowed completion:(void (^)(NSString *,NSString *,NSString *))completion {
    NSString *state = randomString(), *nonce = randomString(), *verifier = randomString();
    if (!state || !nonce || !verifier) {completion(nil,nil,@"could not initialize secure sign-in.");return;}
    BOOL adding = [registration isEqual:initialClient];
    self.listener = [ReviewLoopback new];
    __block NSString *callback = nil;
    callback = [self.listener startWithState:state completion:^(NSString *code, NSString *issued, NSString *error) {
        self.listener = nil;
        NSString *client = issued.length ? issued : registration;
        if (error || !code.length || [client isEqual:initialClient] || (!adding && ![client isEqual:registration])) {
            completion(nil,nil,error ?: @"invalid chatgpt registration response.");return;
        }
        NSDictionary *fields = @{@"grant_type":@"authorization_code",@"code":code,@"client_id":client,
            @"code_verifier":verifier,@"redirect_uri":callback,@"resource":resource};
        // Never replay a code. Keep the issued client and create a fresh listener and PKCE pair once.
        void (^retry)(void) = nil;
        if (retryAllowed) retry = ^{ [self authorize:client retryAllowed:NO completion:completion]; };
        [self exchange:fields nonce:nonce previous:nil retryGrant:retry completion:^(NSString *token, NSString *failure) {
            completion(client,token,failure);
        }];
    }];
    if (!callback) {self.listener=nil;completion(nil,nil,@"the local sign-in callback could not start.");return;}
    NSMutableDictionary *query = [@{@"response_type":@"code",@"client_id":registration,@"redirect_uri":callback,
        @"resource":resource,@"ext_agent_host_id":hostID(),@"state":state,@"nonce":nonce,
        @"code_challenge_method":@"S256",@"code_challenge":digest(verifier),
        @"scope":@"openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"} mutableCopy];
    if (adding) query[@"agent_name_hint"] = @"referee";
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/api/accounts/authorize?%@",issuer,form(query)]];
    if (![NSWorkspace.sharedWorkspace openURL:url]) {
        [self.listener cancel];
        self.listener=nil;
        completion(nil,nil,@"could not open the sign-in page in your browser.");
    }
}


- (void)accessFor:(NSString *)client completion:(void (^)(NSString *,NSString *))completion {
    NSDictionary *saved = credentials(client);
    NSString *subject = value(saved[@"subject"]);
    if (!subject.length || ![registrations()[client][@"identity"] isEqual:digest(subject)] ||
        ![[value(saved[@"scope"]) componentsSeparatedByString:@" "] containsObject:planScope]) {
        completion(nil,@"sign in to this account again.");return;
    }
    if ([saved[@"expires"] doubleValue] > NSDate.date.timeIntervalSince1970+90 && value(saved[@"access_token"]).length) {
        completion(saved[@"access_token"],nil);return;
    }
    if (!value(saved[@"refresh_token"]).length) {completion(nil,@"sign in again.");return;}
    [self exchange:@{@"grant_type":@"refresh_token",@"refresh_token":saved[@"refresh_token"],
        @"client_id":client,@"resource":resource} nonce:nil previous:saved retryGrant:nil completion:completion];
}

- (void)connect:(void (^)(NSString *))completion {
    NSMutableArray *options = [NSMutableArray array];
    NSDictionary *saved = registrations();
    for (NSString *key in [saved.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [options addObject:@{@"slug":key,@"display_name":saved[key][@"label"]}];
    }
    [options addObject:@{@"slug":initialClient,@"display_name":@"add a chatgpt account or workspace"}];
    NSString *registration = saved.count ? pick(@"chatgpt account",@"choose an account or add another.",options,self.client) : initialClient;
    if (!registration) {completion(@"cancelled.");return;}
    void (^choose)(NSString *,NSString *,NSString *) = ^(NSString *client, NSString *token, NSString *error) {
        if (error || !token.length) {completion(error ?: @"sign-in incomplete.");return;}
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        if (![defaults boolForKey:@"reviewPlanWelcome"]) {
            NSAlert *welcome = [NSAlert new];
            welcome.messageText = @"you’re using your chatgpt plan";
            welcome.informativeText = @"eligible ai requests use your plan or credits. manage usage in chatgpt settings.";
            [welcome addButtonWithTitle:@"got it"];
            [welcome runModal];
            [defaults setBool:YES forKey:@"reviewPlanWelcome"];
        }
        ListPlanModels(token,^(NSArray *models,NSString *failure) {
            if (failure || !models.count) {completion(failure ?: @"no eligible models available.");return;}
            NSString *choice = pick(@"choose a chatgpt model",registrations()[client][@"label"],models,self.model);
            if (!choice) {completion(@"model selection cancelled.");return;}
            self.client = client;
            self.model = choice;
            completion(nil);
        });
    };
    if ([registration isEqual:initialClient]) {
        [self authorize:registration retryAllowed:YES completion:choose];
    } else {
        [self accessFor:registration completion:^(NSString *token,NSString *error) {
            if (!error) {choose(registration,token,nil);return;}
            NSAlert *alert = [NSAlert new];
            alert.messageText = error;
            [alert addButtonWithTitle:@"continue with chatgpt"];
            [alert addButtonWithTitle:@"cancel"];
            if ([alert runModal] == NSAlertFirstButtonReturn) [self authorize:registration retryAllowed:YES completion:choose];
            else completion(@"cancelled.");
        }];
    }
}

- (void)run:(NSString *)instructions text:(NSString *)text completion:(void (^)(NSString *,NSString *))completion {
    if (!self.client || !self.model) {completion(nil,@"select your chatgpt model.");return;}
    [self accessFor:self.client completion:^(NSString *token,NSString *error) {
        if (error) {completion(nil,error);return;}
        RunPlanModel(token,self.model,instructions,text,completion);
    }];
}

- (void)revoke:(NSString *)endpoint fields:(NSDictionary *)fields retries:(int)retries done:(void (^)(BOOL))done {
    [self fetch:endpoint fields:fields completion:^(NSInteger status, NSDictionary *reply) {
        if ((!status || status>=500) && retries>0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(3-retries)*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                [self revoke:endpoint fields:fields retries:retries-1 done:done];
            });
        } else done(status==200);
    }];
}

- (void)signOut:(void (^)(NSString *))completion {
    NSDictionary *accounts = registrations();
    NSMutableArray *options = [NSMutableArray array];
    for (NSString *key in accounts) [options addObject:@{@"slug":key,@"display_name":accounts[key][@"label"]}];
    if (!options.count) {completion(@"no saved chatgpt account.");return;}
    NSString *client = pick(@"sign out of chatgpt",@"remove the selected session from this app.",options,self.client);
    if (!client) {completion(@"cancelled.");return;}
    if ([self.client isEqual:client]) {self.client=nil;self.model=nil;}
    NSString *refresh = value(credentials(client)[@"refresh_token"]);
    void (^clear)(BOOL) = ^(BOOL revoked) {
        OSStatus result = SecItemDelete((__bridge CFDictionaryRef)keychainQuery(client));
        if (result != errSecSuccess && result != errSecItemNotFound) {
            completion(@"could not clear the keychain item. check macos keychain access.");return;
        }
        completion(revoked ? nil : @"local session cleared. remote revocation unconfirmed. check connected apps in chatgpt settings.");
    };
    if (!refresh.length) {clear(NO);return;}
    [self fetch:[issuer stringByAppendingString:@"/.well-known/openid-configuration"] fields:nil completion:^(NSInteger status,NSDictionary *config) {
        NSURL *url = [NSURL URLWithString:value(config[@"revocation_endpoint"])];
        if (status!=200 || ![config[@"issuer"] isEqual:issuer] || ![url.scheme isEqual:@"https"] ||
            ![url.host isEqual:@"auth.openai.com"] || url.user || url.password || url.port) {clear(NO);return;}
        [self revoke:url.absoluteString fields:@{@"token":refresh,@"token_type_hint":@"refresh_token",@"client_id":client}
               retries:2 done:clear];
    }];
}
@end
