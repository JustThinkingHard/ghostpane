// Drives the real Link and Streamer with a test pattern, without a display.
// usage: link_test <port> <pairing file> <seconds> <may pair: 0|1>
// Reads the pairing code on stdin. Prints events, one per line.
#import "link.h"
#import "stream.h"

@interface Driver : NSObject <LinkDelegate>
@property NSString *file;
@property double seconds;
@property Streamer *streamer;
@end

static void finish(NSString *line) {
    puts(line.UTF8String);
    exit(0);
}

@implementation Driver
- (void)linkNeedsCode:(Link *)link {
    puts("needs code");
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        char code[16] = {0};
        if (fgets(code, sizeof code, stdin)) [link submitCode:[@(code) substringToIndex:6]];
    });
}
- (void)link:(Link *)link didPair:(Pairing *)p {
    printf("paired %s\n", p.pcID.UTF8String);
    [@{@"f" : p.fingerprint, @"t" : p.token} writeToFile:self.file atomically:YES];
}
- (void)link:(Link *)link didAcceptWithMonitor:(MonitorMode)m {
    printf("monitor %ux%u %g\n", m.width, m.height, m.hz);
    StreamOptions o = {.width = m.width, .height = m.height, .fps = m.hz, .mbps = 50, .testPattern = YES};
    self.streamer = [[Streamer alloc] initWithLink:link options:o onFailure:^(NSString *e) {
        finish([@"stream failed: " stringByAppendingString:e]);
    }];
    self.streamer.onStats = ^(StreamStats s) {
        printf("stats fps=%.0f mbps=%.1f latency=%.1f max=%.1f skipped=%u\n", s.fps, s.mbps,
               s.latency * 1000, s.maxLatency * 1000, s.skipped);
    };
    [self.streamer startWithDisplay:0];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self.streamer stop];
        [link close];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(),
                       ^{ finish(@"done"); });
    });
}
- (void)link:(Link *)link didEnd:(LinkEnd)end message:(NSString *)message {
    [self.streamer stop];
    finish([NSString stringWithFormat:@"ended %ld: %@", (long)end, message]);
}
@end

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    Driver *driver = [[Driver alloc] init];
    driver.file = @(argv[2]);
    driver.seconds = atof(argv[3]);
    NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:driver.file];
    Pairing *pairing = nil;
    if (saved) {
        pairing = [[Pairing alloc] init];
        pairing.fingerprint = saved[@"f"];
        pairing.token = saved[@"t"];
    }
    Link *link = [[Link alloc] initWithEndpoint:nw_endpoint_create_host("127.0.0.1", argv[1])
                                        pairing:pairing
                                        mayPair:argv[4][0] == '1'
                                        macName:@"Test Mac"];
    link.delegate = driver;
    [link start];
    dispatch_main();
}
