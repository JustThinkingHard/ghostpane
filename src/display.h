// A virtual extended display. It exists for as long as this object does.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

typedef struct {
    uint32_t width, height; // physical pixels
    double hz;
    BOOL hidpi; // UI drawn at 2x; needs dimensions divisible by 4
} DisplayMode;

// Needs a running AppKit event loop: display state reaches a process as
// WindowServer events, and CoreGraphics' view goes stale without them.
@interface VirtualDisplay : NSObject
@property(nonatomic, readonly) CGDirectDisplayID displayID;
@property(nonatomic, readonly) DisplayMode mode;
// Called once on the main queue: with nil when ready, or with an error, also
// later if macOS removes the display.
- (instancetype)initWithMode:(DisplayMode)mode handler:(void (^)(NSString *error))handler;
- (void)invalidate; // removes the display; the handler is not called any more
@end
