#import <Foundation/Foundation.h>

// Synchronous local scan for use on a background queue. Pages start at one.
NSArray *ReviewEvidence(NSString *absolutePDFPath);

NSDictionary *ReviewQuestionEvidence(NSData *pdf, NSString *question, NSString *hint, NSString *phrase);

// Returns a private, in-memory inventory plus extracted page text. Only inventory is displayed.
NSDictionary *ReviewEvidenceSnapshot(NSData *pdf);
NSDictionary *ReviewSearchSnapshot(NSDictionary *snapshot, NSString *question, NSString *hint, NSString *phrase);
