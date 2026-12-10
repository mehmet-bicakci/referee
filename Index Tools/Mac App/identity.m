#import "identity.h"
#import <Security/Security.h>
#import <math.h>

static NSString *const issuer = @"https://auth.openai.com";
static NSString *const discoveryURL = @"https://auth.openai.com/.well-known/openid-configuration";
static NSString *const keySetURL = @"https://auth.openai.com/.well-known/jwks.json";

static BOOL nonemptyString(id value) {
    return [value isKindOfClass:NSString.class] && [value length] > 0;
}

static NSDictionary *jsonObject(NSData *data) {
    if (!data.length || data.length > 1024 * 1024) return nil;
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static NSData *base64URLBytes(NSString *text) {
    if (!nonemptyString(text) || text.length % 4 == 1 ||
        [text rangeOfString:@"[^a-zA-Z0-9_-]" options:NSRegularExpressionSearch].location != NSNotFound) return nil;
    NSString *base64 = [[text stringByReplacingOccurrencesOfString:@"-" withString:@"+"]
                        stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    NSUInteger padding = (4 - base64.length % 4) % 4;
    NSString *padded = [base64 stringByAppendingString:[@"==" substringToIndex:padding]];
    NSData *bytes = [[NSData alloc] initWithBase64EncodedString:padded options:0];
    return [[bytes base64EncodedStringWithOptions:0] isEqual:padded] ? bytes : nil;
}

// Security.framework expects a PKCS #1 sequence of two positive DER integers.
static NSData *derElement(uint8_t tag, NSData *bytes) {
    BOOL pad = tag == 0x02 && (((const uint8_t *)bytes.bytes)[0] & 0x80);
    NSUInteger count = bytes.length + (pad ? 1 : 0);
    uint8_t header[5] = {tag};
    NSUInteger width = 1;
    if (count < 128) {
        header[width++] = (uint8_t)count;
    } else {
        header[width++] = count < 256 ? 0x81 : 0x82;
        if (count >= 256) header[width++] = (uint8_t)(count >> 8);
        header[width++] = (uint8_t)count;
    }
    NSMutableData *encoded = [NSMutableData dataWithBytes:header length:width + (pad ? 1 : 0)];
    [encoded appendData:bytes];
    return encoded;
}

static BOOL matchesSignature(NSDictionary *jwk, NSData *message, NSData *signature) {
    if (![jwk[@"kty"] isEqual:@"RSA"] || (jwk[@"alg"] && ![jwk[@"alg"] isEqual:@"RS256"]) ||
        (jwk[@"use"] && ![jwk[@"use"] isEqual:@"sig"])) return NO;
    id operations = jwk[@"key_ops"];
    if (operations && (![operations isKindOfClass:NSArray.class] || ![operations containsObject:@"verify"])) return NO;
    NSData *n = base64URLBytes(jwk[@"n"]);
    NSData *e = base64URLBytes(jwk[@"e"]);
    if (n.length < 256 || n.length > 1024 || !e.length || e.length > 8 || signature.length != n.length) return NO;
    NSMutableData *integers = [derElement(0x02,n) mutableCopy];
    [integers appendData:derElement(0x02,e)];
    NSDictionary *attributes = @{(__bridge id)kSecAttrKeyType:(__bridge id)kSecAttrKeyTypeRSA,
                                 (__bridge id)kSecAttrKeyClass:(__bridge id)kSecAttrKeyClassPublic};
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)derElement(0x30,integers),
                                          (__bridge CFDictionaryRef)attributes,NULL);
    if (!key) return NO;
    BOOL valid = SecKeyVerifySignature(key,kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,
                                       (__bridge CFDataRef)message,(__bridge CFDataRef)signature,NULL);
    CFRelease(key);
    return valid;
}

static BOOL timestamp(id value) {
    return [value isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID() &&
           isfinite([value doubleValue]) && [value doubleValue] > 0;
}

static NSString *verifiedSubject(NSArray<NSString *> *parts, NSString *clientID, NSString *nonce, NSArray *keys) {
    NSDictionary *header = jsonObject(base64URLBytes(parts[0]));
    if (![header[@"alg"] isEqual:@"RS256"] || !nonemptyString(header[@"kid"]) ||
        header[@"crit"] || header[@"b64"] || ![keys isKindOfClass:NSArray.class]) return nil;
    NSDictionary *signingKey = nil;
    for (NSDictionary *key in keys) {
        if (![key isKindOfClass:NSDictionary.class] || ![header[@"kid"] isEqual:key[@"kid"]]) continue;
        if (signingKey) return nil;
        signingKey = key;
    }
    NSString *signedText = [NSString stringWithFormat:@"%@.%@",parts[0],parts[1]];
    if (!signingKey || !matchesSignature(signingKey,[signedText dataUsingEncoding:NSASCIIStringEncoding],
                                          base64URLBytes(parts[2]))) return nil;

    NSDictionary *claims = jsonObject(base64URLBytes(parts[1]));
    if (![issuer isEqual:claims[@"iss"]] || !nonemptyString(claims[@"sub"])) return nil;
    // This application trusts only its own issued audience.
    id audience = claims[@"aud"];
    if (![clientID isEqual:audience] && ![@[clientID] isEqual:audience]) return nil;
    if (claims[@"azp"] && ![clientID isEqual:claims[@"azp"]]) return nil;
    if (nonce && ![nonce isEqual:claims[@"nonce"]]) return nil;
    NSNumber *issued = claims[@"iat"], *expiry = claims[@"exp"], *start = claims[@"nbf"];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (!timestamp(issued) || !timestamp(expiry) || issued.doubleValue > now + 60 ||
        expiry.doubleValue <= now || issued.doubleValue >= expiry.doubleValue ||
        (start && (!timestamp(start) || start.doubleValue > now))) return nil;
    return claims[@"sub"];
}

@interface IdentityDocuments : NSObject <NSURLSessionTaskDelegate>
@end

@implementation IdentityDocuments
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}
@end

static void fetchDocument(NSURLSession *session, NSString *address, void (^callback)(NSDictionary *)) {
    NSURL *url = [NSURL URLWithString:address];
    [[session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        BOOL ok = !error && [response isKindOfClass:NSHTTPURLResponse.class] &&
                  [(NSHTTPURLResponse *)response statusCode] == 200 && [response.URL isEqual:url];
        callback(ok ? jsonObject(data) : nil);
    }] resume];
}

void VerifyChatGPTIdentity(NSString *jwt, NSString *clientID, NSString *nonce,
                           void (^completion)(NSString *,NSString *)) {
    NSArray *parts = nonemptyString(jwt) && jwt.length <= 65536 ? [jwt componentsSeparatedByString:@"."] : nil;
    if (parts.count != 3 || !nonemptyString(clientID) || [clientID isEqual:@"dynamic_agent_client"] ||
        (nonce && !nonemptyString(nonce))) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil,@"missing or invalid sign-in details."); });
        return;
    }
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCache = nil;
    config.HTTPCookieStorage = nil;
    config.URLCredentialStorage = nil;
    config.timeoutIntervalForResource = 20;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:[IdentityDocuments new]
                                                     delegateQueue:NSOperationQueue.mainQueue];
    // Fetch only known public documents. The token and its header never select a host.
    fetchDocument(session,discoveryURL,^(NSDictionary *metadata) {
        id algorithms = metadata[@"id_token_signing_alg_values_supported"];
        if (![issuer isEqual:metadata[@"issuer"]] || ![keySetURL isEqual:metadata[@"jwks_uri"]] ||
            ![algorithms isKindOfClass:NSArray.class] || ![algorithms containsObject:@"RS256"]) {
            [session finishTasksAndInvalidate];
            completion(nil,@"could not verify the sign-in provider. check your connection and try again.");
            return;
        }
        fetchDocument(session,keySetURL,^(NSDictionary *keys) {
            [session finishTasksAndInvalidate];
            NSString *subject = verifiedSubject(parts,clientID,nonce,keys[@"keys"]);
            completion(subject,subject ? nil : @"could not verify the account identity. please sign in again.");
        });
    });
}
