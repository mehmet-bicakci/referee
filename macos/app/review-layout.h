#import <Cocoa/Cocoa.h>

// Only the split view order changes. Keep both live views, including unsaved edits.
static inline void setReviewLayout(NSSplitView *split, NSView *reader, NSString *mode, NSString *paperSide) {
    if (split.arrangedSubviews.count != 2 || ![split.arrangedSubviews containsObject:reader]) return;
    BOOL right = [paperSide isEqual:@"right"];
    if ((split.arrangedSubviews.firstObject == reader) == right) {
        [split insertArrangedSubview:split.arrangedSubviews.lastObject atIndex:0];
    }
    CGFloat width = split.bounds.size.width - split.dividerThickness;
    CGFloat fraction = [mode isEqual:@"reading"] ? .30 : ([mode isEqual:@"report"] ? .60 : .50);
    CGFloat editorWidth = floor(MIN(width - 390, MAX(325, width * fraction)));
    [split setPosition:(right ? editorWidth : width - editorWidth) ofDividerAtIndex:0];
}
