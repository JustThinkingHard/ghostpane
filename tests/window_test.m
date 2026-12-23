// Draws the window with sample data. usage: window_test <folder for the PNGs>
#import "window.h"

@interface Sample : NSObject <StatusWindowDelegate>
@property WindowState *state;
@property int closed;
@end
@implementation Sample
- (WindowState *)windowState { return self.state; }
- (void)windowDidPressPC:(NSString *)key {}
- (void)windowDidPressPermission {}
- (void)windowDidPressConnectByAddress {}
- (void)windowDidToggleLargeText {}
- (void)windowDidToggleOpenAtLogin {}
- (void)windowDidClose { self.closed++; }
@end

static PCRow *row(NSString *name, NSString *detail, NSString *button) {
    PCRow *r = [[PCRow alloc] init];
    r.key = r.name = name;
    r.detail = detail;
    r.button = button;
    return r;
}

static WindowState *state(WindowLevel level, NSString *title, NSString *detail, NSArray *rows, BOOL permission) {
    WindowState *s = [[WindowState alloc] init];
    s.level = level;
    s.title = title;
    s.detail = detail;
    s.rows = rows;
    s.needsPermission = permission;
    s.openAtLogin = YES;
    return s;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSDictionary<NSString *, WindowState *> *samples = @{
            @"connected" : state(WindowConnected, @"Connected to GAMING-PC", @"2560 × 1440 at 144 Hz · 143 fps · 9 ms delay",
                                 @[ row(@"GAMING-PC", @"Connected", @"Disconnect"), row(@"LAPTOP", @"New: needs a code", @"Connect"),
                                    row(@"OFFICE", @"Paired, not on the network", nil) ], NO),
            @"empty" : state(WindowIdle, @"Not connected", @"Choose a PC to extend your screen to.", @[], YES),
        };
        Sample *sample = [[Sample alloc] init];
        StatusWindow *window = [[StatusWindow alloc] init];
        window.delegate = sample;
        for (NSString *appearance in @[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]) {
            NSApp.appearance = [NSAppearance appearanceNamed:appearance];
            for (NSString *name in samples) {
                sample.state = samples[name];
                [window show];
                [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
                NSView *view = window.window.contentView.superview;
                NSBitmapImageRep *image = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
                [view cacheDisplayInRect:view.bounds toBitmapImageRep:image];
                NSString *file = [NSString stringWithFormat:@"%s/%@-%@.png", argv[1], name, appearance];
                [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:file atomically:YES];
                [window.window close];
                if (window.window || sample.closed != 1) return 1;
                sample.closed = 0;
            }
        }
    }
}
