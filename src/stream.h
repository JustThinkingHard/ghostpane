// Captures a display, encodes it in HEVC and sends it to a socket.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

typedef struct {
    uint32_t width, height; // physical pixels
    double fps, mbps;
    BOOL testPattern; // send a generated image instead of the display
    BOOL stats;
} StreamOptions;

@interface Streamer : NSObject
// onFailure is called at most once, on the main queue.
- (instancetype)initWithSocket:(int)fd
                       options:(StreamOptions)options
                     onFailure:(void (^)(NSString *message))onFailure;
- (void)startWithDisplay:(CGDirectDisplayID)display;
- (void)stop;
@end
