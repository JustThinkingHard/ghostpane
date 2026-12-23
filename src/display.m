#import "display.h"
#import "CGVirtualDisplayPrivate.h"

static const double STEP = 0.05;
static const int MAX_STEPS = 160; // 8 s in all

static BOOL isOnline(CGDirectDisplayID display) {
    CGDirectDisplayID ids[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess) return NO;
    for (uint32_t i = 0; i < count; i++)
        if (ids[i] == display) return YES;
    return NO;
}

static void unmirror(CGDirectDisplayID display) {
    CGDisplayConfigRef config;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return;
    // Break the mirror from whichever side is the copy.
    CGDirectDisplayID ids[32];
    uint32_t count = 0;
    CGGetOnlineDisplayList(32, ids, &count);
    for (uint32_t i = 0; i < count; i++) {
        CGDirectDisplayID source = CGDisplayMirrorsDisplay(ids[i]);
        if (source == display || (ids[i] == display && source != kCGNullDirectDisplay))
            CGConfigureDisplayMirrorOfDisplay(config, ids[i], kCGNullDirectDisplay);
    }
    CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
}

static BOOL modeMatches(CGDisplayModeRef m, DisplayMode wanted) {
    uint32_t scale = wanted.hidpi ? 2 : 1;
    return CGDisplayModeGetPixelWidth(m) == wanted.width &&
           CGDisplayModeGetPixelHeight(m) == wanted.height &&
           CGDisplayModeGetWidth(m) == wanted.width / scale &&
           CGDisplayModeGetHeight(m) == wanted.height / scale &&
           fabs(CGDisplayModeGetRefreshRate(m) - wanted.hz) < 0.1;
}

static BOOL hasMode(CGDirectDisplayID display, DisplayMode wanted) {
    CGDisplayModeRef current = CGDisplayCopyDisplayMode(display);
    BOOL matches = current && modeMatches(current, wanted);
    CGDisplayModeRelease(current);
    return matches;
}

// macOS restores the mode last used by a display with our identity, even when
// that is not the size requested now, so select the mode explicitly.
static void selectMode(CGDirectDisplayID display, DisplayMode wanted) {
    NSDictionary *all = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes : @YES};
    NSArray *modes =
        CFBridgingRelease(CGDisplayCopyAllDisplayModes(display, (__bridge CFDictionaryRef)all));
    for (id m in modes) {
        if (!modeMatches((__bridge CGDisplayModeRef)m, wanted)) continue;
        CGDisplaySetDisplayMode(display, (__bridge CGDisplayModeRef)m, NULL);
        return;
    }
}

@implementation VirtualDisplay {
    CGVirtualDisplay *_display;
    void (^_handler)(NSString *);
    NSTimer *_timer;
    int _step;
}

- (instancetype)initWithMode:(DisplayMode)mode handler:(void (^)(NSString *))handler {
    if ((self = [super init])) {
        _mode = mode;
        _handler = [handler copy];
        __weak VirtualDisplay *weakSelf = self;
        _timer = [NSTimer timerWithTimeInterval:STEP repeats:YES block:^(NSTimer *t) {
            [weakSelf advance];
        }];
        [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)dealloc {
    [_timer invalidate];
}

- (void)invalidate {
    [_timer invalidate];
    _timer = nil;
    _handler = nil;
    _display = nil;
}

- (void)failWith:(NSString *)message {
    void (^handler)(NSString *) = _handler;
    [self invalidate];
    if (handler) handler(message);
}

// Display changes are asynchronous: each step checks the state and moves on.
- (void)advance {
    int step = _step++;
    if (!_display) {
        if (!NSClassFromString(@"CGVirtualDisplay")) {
            [self failWith:@"This version of macOS does not support virtual displays."];
            return;
        }
        // Creation is refused while a display with the same identity is still
        // being removed, so retry for 3 s.
        if (step % 2 == 0 && ![self create] && step >= 60)
            [self failWith:@"macOS refused to create the virtual display. Is Ghostpane already running?"];
        return;
    }
    CGDirectDisplayID display = _display.displayID;
    BOOL online = isOnline(display);
    if (online && !CGDisplayIsInMirrorSet(display) && hasMode(display, _mode)) {
        [_timer invalidate];
        _timer = nil;
        _displayID = display;
        _handler(nil);
        return;
    }
    if (step >= MAX_STEPS) {
        [self failWith:[NSString stringWithFormat:@"macOS could not set the virtual display to %ux%u at %g Hz.",
                                                  _mode.width, _mode.height, _mode.hz]];
        return;
    }
    // Leave some time between attempts for the previous one to take effect.
    if (!online || step % 5) return;
    if (CGDisplayIsInMirrorSet(display))
        unmirror(display);
    else
        selectMode(display, _mode);
}

- (BOOL)create {
    Class Descriptor = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class Settings = NSClassFromString(@"CGVirtualDisplaySettings");
    Class Mode = NSClassFromString(@"CGVirtualDisplayMode");
    Class Display = NSClassFromString(@"CGVirtualDisplay");

    CGVirtualDisplayDescriptor *d = [[Descriptor alloc] init];
    d.name = @"Ghostpane";
    // Stable identity, so macOS remembers the display's arrangement.
    d.vendorID = 0x6770;
    d.productID = 0x0001;
    d.serialNumber = 1;
    d.maxPixelsWide = _mode.width;
    d.maxPixelsHigh = _mode.height;
    double mmPerPixel = 25.4 / (_mode.hidpi ? 218.0 : 109.0);
    d.sizeInMillimeters = CGSizeMake(_mode.width * mmPerPixel, _mode.height * mmPerPixel);
    // sRGB primaries, D65 white.
    d.redPrimary = CGPointMake(0.640, 0.330);
    d.greenPrimary = CGPointMake(0.300, 0.600);
    d.bluePrimary = CGPointMake(0.150, 0.060);
    d.whitePoint = CGPointMake(0.3127, 0.3290);
    d.queue = dispatch_get_main_queue();
    __weak VirtualDisplay *weakSelf = self;
    d.terminationHandler = ^(id a, id b) {
        [weakSelf failWith:@"macOS removed the virtual display."];
    };

    CGVirtualDisplay *display = [[Display alloc] initWithDescriptor:d];
    if (!display || display.displayID == kCGNullDirectDisplay) return NO;

    // Modes are in points: with hiDPI, macOS renders them at twice the size.
    uint32_t scale = _mode.hidpi ? 2 : 1;
    CGVirtualDisplaySettings *s = [[Settings alloc] init];
    s.hiDPI = _mode.hidpi;
    s.modes = @[ [[Mode alloc] initWithWidth:_mode.width / scale
                                      height:_mode.height / scale
                                 refreshRate:_mode.hz] ];
    if (![display applySettings:s]) return NO;
    _display = display;
    return YES;
}

@end
