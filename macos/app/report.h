#import <Cocoa/Cocoa.h>

// Pass only the final text approved for this audience.
NSData *ReviewExportData(NSString *text, NSString *format, NSError **error);
void ExportReview(NSString *text, NSString *format, NSString *audience, NSWindow *window,
                  BOOL (^stillCurrent)(void), void (^completion)(NSString *status));
