#import <Cocoa/Cocoa.h>

void PickLocalModel(NSWindow *window, void (^completion)(NSString *model, NSString *error));
void CheckLocalModel(NSString *model, void (^completion)(NSString *error));
