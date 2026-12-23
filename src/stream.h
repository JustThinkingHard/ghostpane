// Captures a display, encodes it in HEVC and sends it to a PC.
#import "link.h"
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

typedef struct {
    uint32_t width, height; // physical pixels
    double fps, mbps;
    BOOL testPattern; // send a generated image instead of the display
} StreamOptions;

typedef struct {
    double fps, mbps;
    double latency, maxLatency; // seconds from capture to the PC's player, and back
    unsigned skipped;           // frames dropped because the link was slow
} StreamStats;

@interface Streamer : NSObject
@property(nonatomic, copy) void (^onStats)(StreamStats); // main queue, every 2 s; set before starting
// onFailure is called at most once, on the main queue. Network failures are
// reported by the link instead.
- (instancetype)initWithLink:(Link *)link
                     options:(StreamOptions)options
                   onFailure:(void (^)(NSString *message))onFailure;
- (void)startWithDisplay:(CGDirectDisplayID)display;
- (void)stop;
@end
