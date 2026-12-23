// Draws the app icon. usage: icon <size> <out.png>
#import <AppKit/AppKit.h>

int main(int argc, char **argv) {
    int size = atoi(argv[1]);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:size pixelsHigh:size
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t scaleBy:size / 100.0];
    [t concat];
    NSBezierPath *(^box)(double, double, double, double, double) = ^(double x, double y, double w, double h, double r) {
        return [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, w, h) xRadius:r yRadius:r];
    };
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.36 green:0.31 blue:0.90 alpha:1]
                                   endingColor:[NSColor colorWithSRGBRed:0.13 green:0.11 blue:0.38 alpha:1]]
        drawInBezierPath:box(8, 8, 84, 84, 19) angle:-90];
    // A solid pane, and its ghost beside it.
    [[NSColor colorWithWhite:1 alpha:0.35] setFill];
    [box(41, 27, 38, 28, 4) fill];
    [NSColor.whiteColor setFill];
    [box(21, 43, 38, 28, 4) fill];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(argv[2]) atomically:YES];
}
