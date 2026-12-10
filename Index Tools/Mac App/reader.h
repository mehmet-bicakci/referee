#import <Cocoa/Cocoa.h>

@interface ReviewReader : NSView
- (instancetype)initWithRoot:(NSURL *)root sources:(NSArray *)sources;
@property (nonatomic) BOOL externalAllowed;
- (void)showPage:(NSUInteger)page;
- (NSString *)currentPath;
@property (nonatomic, copy) void (^onDocument)(void);
- (void)findTerm:(NSString *)term;
- (NSArray<NSString *> *)extraPaths;
- (void)restorePaths:(NSArray *)paths;
@property (nonatomic, copy) void (^onChange)(void);
@end
