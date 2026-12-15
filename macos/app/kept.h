#import <Foundation/Foundation.h>

@interface ReviewKeptPDFs : NSObject
- (instancetype)initWithArchive:(NSURL *)archive row:(NSDictionary *)row;
+ (NSArray<NSDictionary *> *)savedRowsForArchive:(NSURL *)archive;
- (NSArray<NSDictionary *> *)copies;
- (NSDictionary *)keep:(NSData *)bytes label:(NSString *)label error:(NSError **)error;
- (BOOL)remove:(NSString *)digest error:(NSError **)error;
@end
