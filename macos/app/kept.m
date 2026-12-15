#import "kept.h"
#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <sys/file.h>
#import <unistd.h>

static const NSUInteger PDFLimit=128*1024*1024;
static const NSUInteger ManifestLimit=4*1024*1024;
static const char *Manifest="collection.json";

static BOOL fail(NSError **error,NSString *message) {
    if (error) *error=[NSError errorWithDomain:@"local.peer-review.kept-pdfs" code:1
        userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}
static NSString *str(id value) {return [value isKindOfClass:NSString.class] ? value : @"";}
static NSString *part(NSString *value, NSUInteger limit) {
    return value.length>limit ? [value substringToIndex:limit] : value;
}
static BOOL matches(NSString *s,NSString *pattern) {
    return s.length && [s rangeOfString:pattern options:NSRegularExpressionSearch].location==0;
}
static NSString *digest(NSData *bytes) {
    if (!bytes.length || bytes.length>PDFLimit) return nil;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,hash);
    char out[2*CC_SHA256_DIGEST_LENGTH+1];
    static const char digits[]="0123456789abcdef";
    for(NSUInteger i=0;i<CC_SHA256_DIGEST_LENGTH;i++){out[2*i]=digits[hash[i]>>4];out[2*i+1]=digits[hash[i]&15];}
    out[sizeof(out)-1]=0;
    return @(out);
}
static NSString *storeName(NSURL *archive) {
    NSString *bundle=NSBundle.mainBundle.bundleIdentifier;
    if ([bundle isEqual:@"local.peer-review.workspace.kept-fixture"]) return @"Referee Fictional Test";
    return @"Referee 3";
}
static NSURL *supportURL(NSURL *archive) {
    return [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
}
static NSString *archiveID(NSURL *archive) {
    return digest([archive.path.stringByResolvingSymlinksInPath dataUsingEncoding:NSUTF8StringEncoding]);
}
static NSURL *archiveURLFor(NSURL *archive) {
    return [[supportURL(archive) URLByAppendingPathComponent:storeName(archive) isDirectory:YES]
        URLByAppendingPathComponent:archiveID(archive) isDirectory:YES];
}
static BOOL privateFD(int fd, BOOL directory) {
    struct stat s;
    return fd>=0 && fstat(fd,&s)==0 && s.st_uid==geteuid() && !(s.st_mode&0077) &&
        (directory ? S_ISDIR(s.st_mode) : S_ISREG(s.st_mode) && s.st_nlink==1);
}
static int openDirectory(int parent,const char *name,BOOL create) {
    if (create && mkdirat(parent,name,0700)<0 && errno!=EEXIST) return -1;
    int fd=openat(parent,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
    if(!privateFD(fd,YES)){if(fd>=0)close(fd);return -1;}
    return fd;
}
static int openArchive(NSURL *archive,BOOL create) {
    NSURL *url=supportURL(archive);
    NSString *identifier=archiveID(archive);
    if(!url || !identifier) return -1;
    int base=open(url.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
    if(base<0) return -1;
    int group=openDirectory(base,storeName(archive).fileSystemRepresentation,create);
    close(base);
    if(group<0) return -1;
    int root=openDirectory(group,identifier.fileSystemRepresentation,create);
    close(group);
    return root;
}
static NSData *readChild(int dir,const char *name,NSUInteger max,BOOL *missing) {
    if(missing)*missing=NO;
    int fd=openat(dir,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0){if(missing)*missing=errno==ENOENT;return nil;}
    struct stat s;
    if(!privateFD(fd,NO) || fstat(fd,&s)!=0 || s.st_size<1 || s.st_size>max) {close(fd);return nil;}
    NSFileHandle *handle=[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    NSData *value=[handle readDataUpToLength:(NSUInteger)s.st_size error:nil];
    [handle closeFile];
    return value.length==(NSUInteger)s.st_size ? value : nil;
}
static BOOL atomicWrite(int dir,const char *name,NSData *bytes) {
    NSString *work=[@"tmp-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd=openat(dir,work.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
    if(fd<0) return NO;
    NSFileHandle *handle=[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    BOOL okay=[handle writeData:bytes error:nil] && [handle synchronizeAndReturnError:nil];
    BOOL closed=[handle closeAndReturnError:nil];
    if(okay && closed && renameat(dir,work.fileSystemRepresentation,dir,name)==0) return YES;
    unlinkat(dir,work.fileSystemRepresentation,0);
    return NO;
}
static BOOL hashOkay(NSString *s) {return s.length==64 && matches(s,@"^[0-9a-f]{64}$");}
static BOOL keyOkay(NSString *s) {return s.length==27 && matches(s,@"^pr-[0-9a-f]{24}$");}
static NSString *extension(NSDictionary *item) {
    NSString *ext=str(item[@"extension"]);
    return !ext.length ? @".pdf" : (matches(ext,@"^[.][a-z0-9]{1,5}$") ? ext : nil);
}
static BOOL validManifest(id object,NSString *key) {
    if(![object isKindOfClass:NSDictionary.class] || ![object[@"format"] isEqual:@1] ||
       ![object[@"key"] isEqual:key] || !str(object[@"archiveKey"]).length ||
       ![object[@"items"] isKindOfClass:NSArray.class] || [object[@"items"] count]>500) return NO;
    NSMutableSet *seen=[NSMutableSet set];
    for(id item in object[@"items"]){
        if(![item isKindOfClass:NSDictionary.class]) return NO;
        NSString *hash=str(item[@"hash"]),*label=str(item[@"label"]);
        if(!hashOkay(hash) || [seen containsObject:hash] || !label.length || label.length>255 ||
           [label containsString:@"/"] || !str(item[@"keptAt"]).length || !extension(item)) return NO;
        [seen addObject:hash];
    }
    return YES;
}
static NSDictionary *readManifest(int dir,NSString *key,BOOL *missing) {
    NSData *bytes=readChild(dir,Manifest,ManifestLimit,missing);
    id document=bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
    return validManifest(document,key) ? document : nil;
}
static NSData *encoded(NSDictionary *document) {
    NSData *bytes=[NSJSONSerialization dataWithJSONObject:document options:NSJSONWritingSortedKeys error:nil];
    return bytes.length && bytes.length<=ManifestLimit ? bytes : nil;
}

@implementation ReviewKeptPDFs {
    NSURL *_archive;
    NSString *_key;
    NSDictionary *_record;
}
- (instancetype)initWithArchive:(NSURL *)archive row:(NSDictionary *)row {
    if (!(self=[super init])) return nil;
    NSString *key=str(row[@"workflow"][@"review_key"]);
    NSString *raw=str(row[@"key"]);
    if (!archive.isFileURL || !keyOkay(key) || !raw.length) return nil;
    // Confirm the clear-text workspace key belongs to this opaque archive folder.
    NSString *rawHash=digest([raw dataUsingEncoding:NSUTF8StringEncoding]);
    if(rawHash.length<24 || ![key isEqual:[@"pr-" stringByAppendingString:[rawHash substringToIndex:24]]]) return nil;
    _archive=[archive copy];_key=[key copy];
    _record=@{@"format":@1,@"key":key,@"archiveKey":raw,
        @"title":part(str(row[@"title"]),500),@"id":part(str(row[@"id"]),220),@"venue":part(str(row[@"venue"]),300)};
    return self;
}
- (BOOL)withCase:(BOOL)create exclusive:(BOOL)exclusive run:(BOOL(^)(int,NSError **))operation error:(NSError **)error {
    int a=openArchive(_archive,create);
    if(a<0)return fail(error,@"private pdf storage is unavailable or not owner-only.");
    int d=openDirectory(a,_key.fileSystemRepresentation,create);
    close(a);
    if(d<0)return fail(error,@"could not open private storage for this review.");
    int lock=openat(d,".collection.lock",O_RDWR|(create?O_CREAT:0)|O_NOFOLLOW,0600);
    @try {
        if(!privateFD(lock,NO)||flock(lock,(exclusive?LOCK_EX:LOCK_SH)|LOCK_NB)!=0)
            return fail(error,@"private pdf storage is busy or unavailable.");
        return operation(d,error);
    } @finally {
        if(lock>=0)close(lock);
        close(d);
    }
}
- (NSDictionary *)includePath:(NSDictionary *)item {
    NSURL *caseURL=[archiveURLFor(_archive) URLByAppendingPathComponent:_key isDirectory:YES];
    NSString *name=[item[@"hash"] stringByAppendingString:extension(item)];
    NSURL *url=[caseURL URLByAppendingPathComponent:name];
    NSMutableDictionary *result=[item mutableCopy];
    result[@"path"]=url.path;
    return result;
}
- (NSArray<NSDictionary *> *)copies {
    __block NSMutableArray *answer=[NSMutableArray array];
    [self withCase:NO exclusive:NO run:^BOOL(int dir,__unused NSError **error) {
        NSDictionary *document=readManifest(dir,self->_key,NULL);
        if(![document[@"archiveKey"] isEqual:self->_record[@"archiveKey"]])return NO;
        for(NSDictionary *item in document[@"items"]) [answer addObject:[self includePath:item]];
        return YES;
    } error:nil];
    return answer;
}
- (NSDictionary *)keep:(NSData *)bytes label:(NSString *)label error:(NSError **)error {
    NSString *hash=digest(bytes),*title=part(label.lastPathComponent,255);
    if(!hash || !title.length){fail(error,@"only a readable local pdf of up to 128 mb can be kept.");return nil;}
    __block NSDictionary *entry=nil;
    BOOL kept=[self withCase:YES exclusive:YES run:^BOOL(int dir,NSError **inner) {
        BOOL absent=NO;
        NSDictionary *document=readManifest(dir,self->_key,&absent);
        if((!document&&!absent)||(document&&![document[@"archiveKey"] isEqual:self->_record[@"archiveKey"]]))
            return fail(inner,@"this private collection could not be verified. nothing was overwritten.");
        NSMutableArray *items=[document[@"items"] mutableCopy] ?: [NSMutableArray array];
        for(NSDictionary *i in items)if([i[@"hash"] isEqual:hash]) {entry=i;break;}
        NSString *file=[hash stringByAppendingString:extension(entry) ?: @".pdf"];
        BOOL fileMissing=NO;
        NSData *existing=readChild(dir,file.fileSystemRepresentation,PDFLimit,&fileMissing);
        if(existing && ![existing isEqualToData:bytes])
            return fail(inner,@"the existing private copy differs. nothing was overwritten.");
        if(!existing&&!fileMissing)return fail(inner,@"the existing private copy could not be verified.");
        BOOL wrote=NO;
        if(!existing){
            if(!atomicWrite(dir,file.fileSystemRepresentation,bytes))return fail(inner,@"could not save the private pdf. the original was not changed.");
            wrote=YES;
            if(![readChild(dir,file.fileSystemRepresentation,PDFLimit,NULL) isEqualToData:bytes]){
                unlinkat(dir,file.fileSystemRepresentation,0);
                return fail(inner,@"the private copy failed its byte check.");
            }
        }
        if(!entry) {
            if(items.count>=500){if(wrote)unlinkat(dir,file.fileSystemRepresentation,0);return fail(inner,@"this review has reached its private copy limit.");}
            entry=@{@"hash":hash,@"label":title,@"keptAt":[NSISO8601DateFormatter.new stringFromDate:NSDate.date]};
            [items addObject:entry];
            NSMutableDictionary *next=[self->_record mutableCopy];
            next[@"items"]=items;
            NSData *manifest=encoded(next);
            if(!manifest || !atomicWrite(dir,Manifest,manifest)){
                if(wrote)unlinkat(dir,file.fileSystemRepresentation,0);
                entry=nil;
                return fail(inner,@"the private copy could not be registered. the original was not changed.");
            }
        }
        return YES;
    } error:error];
    return kept && entry ? [self includePath:entry] : nil;
}
- (BOOL)remove:(NSString *)hash error:(NSError **)error {
    if(!hashOkay(hash))return fail(error,@"invalid private copy.");
    return [self withCase:NO exclusive:YES run:^BOOL(int dir,NSError **inner) {
        NSDictionary *doc=readManifest(dir,self->_key,NULL);
        if(![doc[@"archiveKey"] isEqual:self->_record[@"archiveKey"]])return fail(inner,@"could not verify the private collection.");
        NSMutableArray *items=[doc[@"items"] mutableCopy];
        NSUInteger i=[items indexOfObjectPassingTest:^BOOL(NSDictionary *item,__unused NSUInteger i,__unused BOOL *stop){
            return [item[@"hash"] isEqual:hash];
        }];
        if(i==NSNotFound)return fail(inner,@"the private copy is no longer listed.");
        NSDictionary *target=items[i];
        if([target[@"intakeReceipts"] count])return fail(inner,@"this is an original filed by referee, not a removable private copy.");
        [items removeObjectAtIndex:i];
        NSMutableDictionary *next=[doc mutableCopy];next[@"items"]=items;
        NSData *nextData=encoded(next),*priorData=encoded(doc);
        if(!nextData||!priorData||!atomicWrite(dir,Manifest,nextData))return fail(inner,@"could not update the private list.");
        NSString *file=[hash stringByAppendingString:extension(target)];
        if(unlinkat(dir,file.fileSystemRepresentation,0)!=0 && errno!=ENOENT){
            atomicWrite(dir,Manifest,priorData);
            return fail(inner,@"could not remove the private copy. the original was not touched.");
        }
        return YES;
    } error:error];
}
+ (NSArray<NSDictionary *> *)savedRowsForArchive:(NSURL *)archive {
    NSURL *url=archiveURLFor(archive);
    if(!url)return @[];
    NSArray<NSString *> *keys=[NSFileManager.defaultManager contentsOfDirectoryAtPath:url.path error:nil] ?: @[];
    int dir=openArchive(archive,NO);
    if(dir<0)return @[];
    NSMutableArray *rows=[NSMutableArray array];
    @try {
        for(NSString *key in keys){
            if(!keyOkay(key))continue;
            int child=openDirectory(dir,key.fileSystemRepresentation,NO);
            if(child<0)continue;
            NSDictionary *doc=readManifest(child,key,NULL);
            close(child);
            if(![doc[@"items"] count])continue;
            NSDictionary *row=@{@"key":doc[@"archiveKey"],@"title":str(doc[@"title"]),@"id":str(doc[@"id"]),
                @"venue":str(doc[@"venue"]),@"sources":@[],@"keptOnly":@YES,
                @"year":doc[@"year"] ?: NSNull.null,
                @"workflow":@{@"review_key":key}};
            if([[self alloc] initWithArchive:archive row:row])[rows addObject:row];
        }
    } @finally {close(dir);}
    return rows;
}
@end
