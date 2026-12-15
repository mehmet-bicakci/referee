#import <Cocoa/Cocoa.h>
#import "kept.h"

@interface ReviewReader : NSView
- (instancetype)initWithRoot:(NSURL *)root sources:(NSArray *)sources;
@property (nonatomic) BOOL externalAllowed;
- (void)showPage:(NSUInteger)page;
- (NSString *)currentPath;
// Visual evidence is one physical page, normalized crop-box geometry and kind only.
// onReadingPosition follows navigation. The host decides when to persist it.
@property (nonatomic, copy) void (^onCapture)(NSDictionary *capture);
@property (nonatomic, copy) void (^onReadingPosition)(NSDictionary *pin);
- (void)openCapture:(NSDictionary *)capture completion:(void (^)(NSString *message))completion;
// Local comparison only. No OCR lines, paths or model calls.
- (void)currentPageText:(void (^)(NSDictionary *result))completion;
// Only exact byte versions are pinnable. No paths or PDF contents in the pin.
- (NSDictionary *)pinCurrentPage;
// Local text search only. The reader returns versioned passages, coverage and exclusions.
- (void)linkedEvidenceForQuestion:(NSString *)question hint:(NSString *)hint phrase:(NSString *)phrase completion:(void (^)(NSDictionary *result))completion;
- (void)evidenceForQuestion:(NSString *)question hint:(NSString *)hint phrase:(NSString *)phrase completion:(void (^)(NSDictionary *result))completion;
- (void)verifySourcePins:(NSArray *)pins completion:(void (^)(NSDictionary *result))completion;
- (void)openPinnedPage:(NSDictionary *)pin completion:(void (^)(NSString *message))completion;
@property (nonatomic, copy) void (^onDocument)(void);
- (void)findTerm:(NSString *)term;
- (NSArray<NSString *> *)extraPaths;
- (void)restorePaths:(NSArray *)paths;
- (void)configureKeptPDFs:(ReviewKeptPDFs *)library;
- (void)refreshManagedFiles;
@property (nonatomic, copy) void (^onNotice)(NSString *message);
@property (nonatomic, copy) BOOL (^canKeep)(void);
@property (nonatomic, copy) void (^onChange)(void);
@end
