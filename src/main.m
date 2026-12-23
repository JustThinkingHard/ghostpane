// ghostpane: a virtual extended display, streamed to a PC until Ctrl+C.
#import "CGVirtualDisplayPrivate.h"
#import "net.h"
#import "stream.h"
#import <AppKit/AppKit.h>
#include <errno.h>
#include <getopt.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

typedef struct {
    uint32_t width, height;
    double fps;
    BOOL hidpi;
    const char *host, *port; // host is NULL to only create the display
    double mbps;
    BOOL sizeSet, fpsSet; // given by the user, so the PC's answer is ignored
    BOOL testPattern, stats;
} Options;

static void usage(FILE *out) {
    fprintf(out,
            "usage: ghostpane [options] [PC]\n"
            "  PC is the address shown by receiver.ps1. Without it, the display is only created.\n"
            "  --port N        TCP port (default 5000)\n"
            "  --bitrate N     video bitrate in Mb/s (default 50)\n"
            "  --size WxH      size in physical pixels (default: the PC's monitor)\n"
            "  --fps N         refresh rate in Hz (default: the PC's monitor)\n"
            "  --hidpi         Retina: same pixels, UI drawn at 2x (for 4K monitors)\n"
            "  --stats         print frame rate, bitrate and latency every 2 s\n"
            "  --test-pattern  send a moving bar and noise instead of the display\n");
}

static BOOL validSize(uint32_t w, uint32_t h) {
    // HEVC 4:2:0 needs even dimensions; 8192 is a generous upper bound.
    return w >= 640 && h >= 480 && w <= 8192 && h <= 8192 && w % 2 == 0 && h % 2 == 0;
}

static BOOL parseSize(const char *s, uint32_t *w, uint32_t *h) {
    int a = 0, b = 0, used = 0;
    if (sscanf(s, "%5dx%5d%n", &a, &b, &used) != 2 || s[used] != '\0') return NO;
    if (a < 0 || b < 0 || !validSize((uint32_t)a, (uint32_t)b)) return NO;
    *w = (uint32_t)a;
    *h = (uint32_t)b;
    return YES;
}

static BOOL parseNumber(const char *s, double min, double max, double *out) {
    char *end = NULL;
    errno = 0;
    double v = strtod(s, &end);
    if (errno || end == s || *end != '\0' || !isfinite(v) || v < min || v > max) return NO;
    *out = v;
    return YES;
}

static BOOL stopRequested = NO;

static void requestStop(void) {
    stopRequested = YES;
    // Wake pump() up.
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                        location:NSZeroPoint
                                   modifierFlags:0
                                       timestamp:0
                                    windowNumber:0
                                         context:nil
                                         subtype:0
                                           data1:0
                                           data2:0]
             atStart:YES];
}

// Runs the event loop for up to `seconds`, or until a stop is requested.
// It must be the AppKit loop: display state reaches us as WindowServer events,
// and a bare CFRunLoop never sees them, leaving CoreGraphics' view stale.
static void pump(double seconds) {
    @autoreleasepool {
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
        NSEvent *event;
        while (!stopRequested && (event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                             untilDate:deadline
                                                                inMode:NSDefaultRunLoopMode
                                                               dequeue:YES]))
            [NSApp sendEvent:event];
    }
}

static BOOL isOnline(CGDirectDisplayID display) {
    CGDirectDisplayID ids[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess) return NO;
    for (uint32_t i = 0; i < count; i++)
        if (ids[i] == display) return YES;
    return NO;
}

// Display changes are asynchronous and need the run loop to reach this process.
static BOOL waitOnline(CGDirectDisplayID display) {
    for (int i = 0; i < 100 && !stopRequested; i++) {
        if (isOnline(display)) return YES;
        pump(0.05);
    }
    return NO;
}

// Removal is tracked by notification: once this process has changed a display
// mode, its own online list keeps showing the display after it is gone.
static CGDirectDisplayID removedDisplay = kCGNullDirectDisplay;

static void onReconfigure(CGDirectDisplayID display, CGDisplayChangeSummaryFlags flags, void *ctx) {
    if (flags & kCGDisplayRemoveFlag) removedDisplay = display;
}

static BOOL waitRemoved(CGDirectDisplayID display) {
    for (int i = 0; i < 100; i++) {
        if (removedDisplay == display || !isOnline(display)) return YES;
        stopRequested = NO; // Keep pumping, even on a second Ctrl+C.
        pump(0.05);
    }
    return NO;
}

static CGVirtualDisplay *createDisplay(Options o) {
    Class Descriptor = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class Settings = NSClassFromString(@"CGVirtualDisplaySettings");
    Class Mode = NSClassFromString(@"CGVirtualDisplayMode");
    Class Display = NSClassFromString(@"CGVirtualDisplay");
    if (!Descriptor || !Settings || !Mode || !Display) {
        fprintf(stderr, "error: CGVirtualDisplay does not exist on this macOS version\n");
        return nil;
    }

    CGVirtualDisplayDescriptor *d = [[Descriptor alloc] init];
    d.name = @"Ghostpane";
    // Stable identity, so macOS remembers the display's arrangement.
    d.vendorID = 0x6770;
    d.productID = 0x0001;
    d.serialNumber = 1;
    d.maxPixelsWide = o.width;
    d.maxPixelsHigh = o.height;
    double mmPerPixel = 25.4 / (o.hidpi ? 218.0 : 109.0);
    d.sizeInMillimeters = CGSizeMake(o.width * mmPerPixel, o.height * mmPerPixel);
    // sRGB primaries, D65 white.
    d.redPrimary = CGPointMake(0.640, 0.330);
    d.greenPrimary = CGPointMake(0.300, 0.600);
    d.bluePrimary = CGPointMake(0.150, 0.060);
    d.whitePoint = CGPointMake(0.3127, 0.3290);
    d.queue = dispatch_get_main_queue();
    d.terminationHandler = ^(id a, id b) {
        fprintf(stderr, "error: macOS terminated the virtual display\n");
        exit(1);
    };

    // Creation is refused while a display with the same identity is still being
    // torn down (just after a kill -9, for instance), so retry for 3 s.
    CGVirtualDisplay *display = nil;
    for (int i = 0; i < 30 && !stopRequested; i++) {
        display = [[Display alloc] initWithDescriptor:d];
        if (display && display.displayID != kCGNullDirectDisplay) break;
        pump(0.1);
    }
    if (stopRequested) return nil;
    if (!display || display.displayID == kCGNullDirectDisplay) {
        fprintf(stderr, "error: macOS refused to create the virtual display "
                        "(is ghostpane already running?)\n");
        return nil;
    }

    // Modes are in points: with hiDPI, macOS renders them at twice the size.
    uint32_t scale = o.hidpi ? 2 : 1;
    CGVirtualDisplaySettings *s = [[Settings alloc] init];
    s.hiDPI = o.hidpi;
    s.modes = @[ [[Mode alloc] initWithWidth:o.width / scale
                                      height:o.height / scale
                                 refreshRate:o.fps] ];
    if (![display applySettings:s]) {
        fprintf(stderr, "error: macOS rejected %ux%u @ %g Hz\n", o.width, o.height, o.fps);
        return nil;
    }
    return display;
}

static BOOL ensureExtended(CGDirectDisplayID display) {
    if (!CGDisplayIsInMirrorSet(display)) return YES;
    CGDisplayConfigRef config;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return NO;
    // Break the mirror from whichever side is the copy.
    CGDirectDisplayID ids[32];
    uint32_t count = 0;
    CGGetOnlineDisplayList(32, ids, &count);
    for (uint32_t i = 0; i < count; i++) {
        CGDirectDisplayID source = CGDisplayMirrorsDisplay(ids[i]);
        if (source == display || (ids[i] == display && source != kCGNullDirectDisplay))
            CGConfigureDisplayMirrorOfDisplay(config, ids[i], kCGNullDirectDisplay);
    }
    if (CGCompleteDisplayConfiguration(config, kCGConfigureForSession) != kCGErrorSuccess)
        return NO;
    for (int i = 0; i < 100 && !stopRequested && CGDisplayIsInMirrorSet(display); i++)
        pump(0.05);
    return !CGDisplayIsInMirrorSet(display);
}

static BOOL modeMatches(CGDisplayModeRef m, Options o) {
    uint32_t scale = o.hidpi ? 2 : 1;
    return CGDisplayModeGetPixelWidth(m) == o.width && CGDisplayModeGetPixelHeight(m) == o.height &&
           CGDisplayModeGetWidth(m) == o.width / scale &&
           CGDisplayModeGetHeight(m) == o.height / scale &&
           fabs(CGDisplayModeGetRefreshRate(m) - o.fps) < 0.1;
}

// macOS restores the mode last used by a display with our identity, even when
// that is not the size requested now, so select the mode explicitly.
static BOOL selectMode(CGDirectDisplayID display, Options o) {
    NSDictionary *all = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes : @YES};
    for (int i = 0; i < 100 && !stopRequested; i++) {
        CGDisplayModeRef current = CGDisplayCopyDisplayMode(display);
        BOOL done = current && modeMatches(current, o);
        CGDisplayModeRelease(current);
        if (done) return YES;

        // Retry every 0.25 s: the mode list can lag behind the display.
        if (i % 5 == 0) {
            NSArray *modes =
                CFBridgingRelease(CGDisplayCopyAllDisplayModes(display, (__bridge CFDictionaryRef)all));
            for (id m in modes) {
                if (!modeMatches((__bridge CGDisplayModeRef)m, o)) continue;
                CGDisplaySetDisplayMode(display, (__bridge CGDisplayModeRef)m, NULL);
                break;
            }
        }
        pump(0.05);
    }
    return NO;
}

static BOOL report(CGDirectDisplayID display) {
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display);
    if (!mode) {
        fprintf(stderr, "error: the virtual display has no active mode\n");
        return NO;
    }
    size_t pw = CGDisplayModeGetPixelWidth(mode), ph = CGDisplayModeGetPixelHeight(mode);
    CGRect b = CGDisplayBounds(display);
    printf("display %u: %zux%zu pixels, %.0fx%.0f points @ %g Hz, at (%.0f, %.0f), extended\n",
           display, pw, ph, b.size.width, b.size.height, CGDisplayModeGetRefreshRate(mode),
           b.origin.x, b.origin.y);
    CGDisplayModeRelease(mode);
    return YES;
}

// Connects without blocking Ctrl+C, and takes the display mode from the PC.
static int connectToPC(Options *o) {
    __block int fd = -1;
    __block BOOL done = NO;
    __block Monitor monitor = {0};
    NSMutableData *error = [NSMutableData dataWithLength:512];
    const char *host = o->host, *port = o->port;
    printf("connecting to %s:%s...\n", host, port);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        Monitor m = {0};
        int s = netConnect(host, port, &m, error.mutableBytes, error.length);
        dispatch_async(dispatch_get_main_queue(), ^{
            fd = s;
            monitor = m;
            done = YES;
        });
    });
    while (!done && !stopRequested) pump(0.02);
    if (!done) return -1;
    if (fd < 0) {
        fprintf(stderr, "error: %s\n", (const char *)error.bytes);
        return -1;
    }
    printf("PC monitor: %ux%u @ %g Hz\n", monitor.width, monitor.height, monitor.hz);
    if (!o->sizeSet) {
        o->width = monitor.width;
        o->height = monitor.height;
    }
    if (!o->fpsSet) o->fps = fmin(monitor.hz, 240);
    if (!validSize(o->width, o->height) || !(o->fps >= 1)) {
        fprintf(stderr, "error: unsupported monitor mode, choose one with --size and --fps\n");
    } else if (o->hidpi && (o->width % 4 || o->height % 4)) {
        fprintf(stderr, "error: --hidpi needs a size divisible by 4\n");
    } else {
        return fd;
    }
    close(fd);
    return -1;
}

static int run(Options o) {
    // Connect to the WindowServer without a Dock icon (see pump).
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

    // Install signal handling first: Ctrl+C during setup must also clean up.
    int signals[] = {SIGINT, SIGTERM, SIGHUP};
    NSMutableArray *sources = [NSMutableArray array];
    for (int i = 0; i < 3; i++) {
        signal(signals[i], SIG_IGN);
        dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL,
                                                       (uintptr_t)signals[i], 0,
                                                       dispatch_get_main_queue());
        dispatch_source_set_event_handler(src, ^{
            requestStop();
        });
        dispatch_resume(src);
        [sources addObject:src];
    }

    int fd = -1;
    if (o.host) {
        if (!o.testPattern && !CGPreflightScreenCaptureAccess()) {
            CGRequestScreenCaptureAccess();
            fprintf(stderr, "error: screen recording is not allowed. Enable the app you run this from in\n"
                            "  System Settings > Privacy & Security > Screen & System Audio Recording,\n"
                            "  then restart that app.\n");
            return 1;
        }
        fd = connectToPC(&o);
        if (fd < 0) return stopRequested ? 0 : 1;
    }

    CGDisplayRegisterReconfigurationCallback(onReconfigure, NULL);
    CGDirectDisplayID displayID;
    __block int status = 0;
    @autoreleasepool {
        CGVirtualDisplay *display = createDisplay(o);
        if (!display) return stopRequested ? 0 : 1;
        displayID = display.displayID;

        BOOL online = waitOnline(displayID);
        BOOL extended = online && ensureExtended(displayID);
        BOOL sized = extended && selectMode(displayID, o);
        if (stopRequested) {
            // Interrupted during setup: just clean up.
        } else if (!online) {
            fprintf(stderr, "error: display %u was created but never came online\n", displayID);
            status = 1;
        } else if (!extended) {
            fprintf(stderr, "error: display %u is stuck in mirror mode\n", displayID);
            status = 1;
        } else if (!sized) {
            fprintf(stderr, "error: could not select %ux%u%s @ %g Hz\n", o.width, o.height,
                    o.hidpi ? " HiDPI" : "", o.fps);
            status = 1;
        } else if (!report(displayID)) {
            status = 1;
        } else {
            Streamer *streamer = nil;
            id<NSObject> activity = nil;
            if (fd >= 0) {
                // Without this, App Nap would slow down a process with no window.
                activity = [NSProcessInfo.processInfo
                    beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep |
                                             NSActivityLatencyCritical
                                      reason:@"Streaming a display"];
                StreamOptions so = {.width = o.width, .height = o.height, .fps = o.fps,
                                    .mbps = o.mbps, .testPattern = o.testPattern, .stats = o.stats};
                streamer = [[Streamer alloc] initWithSocket:fd
                                                    options:so
                                                  onFailure:^(NSString *message) {
                                                      fprintf(stderr, "error: %s\n", message.UTF8String);
                                                      status = 1;
                                                      requestStop();
                                                  }];
                [streamer startWithDisplay:displayID];
                printf("streaming at %g Mb/s\n", o.mbps);
            }
            printf("Ctrl+C to remove it.\n");
            while (!stopRequested) pump(3600);
            [streamer stop];
            if (activity) [NSProcessInfo.processInfo endActivity:activity];
        }
        display = nil; // Removes the display.
    }

    if (!waitRemoved(displayID)) {
        fprintf(stderr, "warning: display %u was not confirmed removed; it goes away on exit\n", displayID);
        return 1;
    }
    printf("display removed\n");
    return status;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    Options o = {.width = 1920, .height = 1080, .fps = 60, .port = "5000", .mbps = 50};
    static const struct option longOptions[] = {{"size", required_argument, NULL, 's'},
                                                {"fps", required_argument, NULL, 'f'},
                                                {"port", required_argument, NULL, 'p'},
                                                {"bitrate", required_argument, NULL, 'b'},
                                                {"test-pattern", no_argument, NULL, 't'},
                                                {"stats", no_argument, NULL, 'S'},
                                                {"hidpi", no_argument, NULL, 'd'},
                                                {"help", no_argument, NULL, 'h'},
                                                {NULL, 0, NULL, 0}};
    int c;
    while ((c = getopt_long(argc, argv, "h", longOptions, NULL)) != -1) {
        switch (c) {
        case 's':
            if (!parseSize(optarg, &o.width, &o.height)) {
                fprintf(stderr, "error: bad --size '%s' (even, 640x480 to 8192x8192)\n", optarg);
                return 2;
            }
            o.sizeSet = YES;
            break;
        case 'f':
            if (!parseNumber(optarg, 1, 240, &o.fps)) {
                fprintf(stderr, "error: bad --fps '%s' (1 to 240)\n", optarg);
                return 2;
            }
            o.fpsSet = YES;
            break;
        case 'p': {
            double port;
            if (!parseNumber(optarg, 1, 65535, &port) || port != floor(port)) {
                fprintf(stderr, "error: bad --port '%s'\n", optarg);
                return 2;
            }
            static char portText[6];
            snprintf(portText, sizeof portText, "%u", (unsigned)port);
            o.port = portText;
            break;
        }
        case 'b':
            if (!parseNumber(optarg, 1, 500, &o.mbps)) {
                fprintf(stderr, "error: bad --bitrate '%s' (1 to 500)\n", optarg);
                return 2;
            }
            break;
        case 't': o.testPattern = YES; break;
        case 'S': o.stats = YES; break;
        case 'd': o.hidpi = YES; break;
        case 'h': usage(stdout); return 0;
        default: usage(stderr); return 2;
        }
    }
    if (optind < argc) o.host = argv[optind++];
    if (optind != argc || (!o.host && (o.testPattern || o.stats))) {
        usage(stderr);
        return 2;
    }
    if (o.hidpi && (o.width % 4 || o.height % 4)) {
        // Halved dimensions must stay even.
        fprintf(stderr, "error: --hidpi needs a size divisible by 4\n");
        return 2;
    }
    return run(o);
}
