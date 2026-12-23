#import "window.h"

static const CGFloat WIDTH = 400, MARGIN = 20;

@implementation PCRow
- (NSString *)signature {
    return [NSString stringWithFormat:@"%@\n%@\n%@\n%@", _key, _name, _detail, _button];
}
@end

@implementation WindowState
@end

@interface StatusWindow () <NSWindowDelegate>
@end

@implementation StatusWindow {
    NSImageView *_dot;
    NSTextField *_title, *_detail;
    NSStackView *_rows;
    NSView *_permission;
    NSButton *_largeText, *_openAtLogin;
    NSString *_signature; // of the rows shown, to rebuild them only when needed
}

static NSTextField *label(NSString *text, CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *l = [NSTextField wrappingLabelWithString:text];
    l.font = [NSFont systemFontOfSize:size weight:weight];
    l.textColor = color;
    l.selectable = NO;
    [l setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                forOrientation:NSLayoutConstraintOrientationHorizontal];
    return l;
}

static NSImageView *symbol(NSString *name, CGFloat size, NSColor *color) {
    NSImage *image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    NSImageView *view = [NSImageView imageViewWithImage:image];
    view.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightRegular];
    view.contentTintColor = color;
    [view setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    return view;
}

static NSStackView *stack(NSUserInterfaceLayoutOrientation orientation, CGFloat spacing, NSArray<NSView *> *views) {
    NSStackView *s = [NSStackView stackViewWithViews:views];
    s.orientation = orientation;
    s.spacing = spacing;
    s.alignment = orientation == NSUserInterfaceLayoutOrientationVertical ? NSLayoutAttributeLeading
                                                                         : NSLayoutAttributeCenterY;
    return s;
}

// An icon, two lines of text, and an optional button at the end.
static NSStackView *line(NSView *icon, NSView *text, NSButton *button) {
    [text setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [button setContentHuggingPriority:NSLayoutPriorityRequired
                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    [button setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                     forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *s = stack(NSUserInterfaceLayoutOrientationHorizontal, 10, button ? @[ icon, text, button ] : @[ icon, text ]);
    s.distribution = NSStackViewDistributionFill;
    [icon.widthAnchor constraintEqualToConstant:24].active = YES;
    return s;
}

- (void)show {
    if (!_window) [self build];
    [self refresh];
    [NSApp activateIgnoringOtherApps:YES];
    [_window makeKeyAndOrderFront:nil];
}

- (void)build {
    const NSUserInterfaceLayoutOrientation vertical = NSUserInterfaceLayoutOrientationVertical;
    _dot = symbol(@"circle.fill", 13, NSColor.tertiaryLabelColor);
    _title = label(@"", 16, NSFontWeightSemibold, NSColor.labelColor);
    _detail = label(@"", 12, NSFontWeightRegular, NSColor.secondaryLabelColor);
    NSStackView *header = line(_dot, stack(vertical, 2, @[ _title, _detail ]), nil);

    NSButton *allow = [NSButton buttonWithTitle:@"Allow…" target:self action:@selector(pressPermission)];
    _permission = line(symbol(@"exclamationmark.triangle.fill", 16, NSColor.systemOrangeColor),
                       stack(vertical, 2, @[
                           label(@"Screen recording is off", 13, NSFontWeightMedium, NSColor.labelColor),
                           label(@"Ghostpane needs it to send the display.", 11, NSFontWeightRegular, NSColor.secondaryLabelColor),
                       ]),
                       allow);

    _rows = stack(vertical, 12, @[]);
    NSButton *address = [NSButton buttonWithTitle:@"Connect by Address…" target:self action:@selector(pressAddress)];
    address.controlSize = NSControlSizeSmall;
    address.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];

    _largeText = [NSButton checkboxWithTitle:@"Larger text (Retina)" target:self action:@selector(toggleLargeText)];
    _openAtLogin = [NSButton checkboxWithTitle:@"Open at login" target:self action:@selector(toggleOpenAtLogin)];

    NSBox *(^separator)(void) = ^{
        NSBox *box = [[NSBox alloc] init];
        box.boxType = NSBoxSeparator;
        return box;
    };
    NSStackView *content = stack(vertical, 14, @[
        header, _permission, separator(),
        label(@"PCs", 11, NSFontWeightSemibold, NSColor.secondaryLabelColor), _rows, address, separator(),
        stack(vertical, 8, @[ _largeText, _openAtLogin ]),
    ]);
    content.edgeInsets = NSEdgeInsetsMake(MARGIN, MARGIN, MARGIN, MARGIN);
    for (NSView *view in content.arrangedSubviews)
        if (view != address) [view.widthAnchor constraintEqualToConstant:WIDTH - 2 * MARGIN].active = YES;
    [content.widthAnchor constraintEqualToConstant:WIDTH].active = YES;

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, WIDTH, 300)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                            backing:NSBackingStoreBuffered
                                              defer:YES];
    _window.title = @"Ghostpane";
    _window.releasedWhenClosed = NO; // ARC owns it
    _window.delegate = self;
    // The list changes size, and the window follows.
    NSViewController *controller = [[NSViewController alloc] init];
    controller.view = content;
    _window.contentViewController = controller;
    _signature = nil;
    [self refresh];
    [_window center];
}

- (void)refresh {
    if (!_window) return;
    WindowState *s = [self.delegate windowState];
    _title.stringValue = s.title;
    _detail.stringValue = s.detail;
    _dot.contentTintColor = s.level == WindowConnected ? NSColor.systemGreenColor
                            : s.level == WindowBusy    ? NSColor.systemOrangeColor
                                                       : NSColor.tertiaryLabelColor;
    _permission.hidden = !s.needsPermission;
    _largeText.state = s.largeText;
    _openAtLogin.state = s.openAtLogin;

    // Statistics come every 2 s: leave the buttons alone unless a row changed.
    NSString *signature = [[s.rows valueForKey:@"signature"] componentsJoinedByString:@"\n\n"];
    if ([signature isEqual:_signature]) return;
    _signature = signature;
    for (NSView *view in _rows.arrangedSubviews.copy) [view removeFromSuperview];
    for (PCRow *row in s.rows) [self addRow:row];
    if (!s.rows.count)
        [self addLine:line(symbol(@"magnifyingglass", 15, NSColor.secondaryLabelColor),
                           label(@"Looking for PCs… Open Ghostpane on your PC, on the same network.", 12,
                                 NSFontWeightRegular, NSColor.secondaryLabelColor),
                           nil)];
}

- (void)addLine:(NSView *)view {
    [_rows addArrangedSubview:view];
    [view.widthAnchor constraintEqualToAnchor:_rows.widthAnchor].active = YES;
}

- (void)addRow:(PCRow *)row {
    NSButton *button = nil;
    if (row.button) {
        button = [NSButton buttonWithTitle:row.button target:self action:@selector(pressPC:)];
        button.identifier = row.key;
        button.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", row.button, row.name];
    }
    NSColor *color = row.button ? NSColor.labelColor : NSColor.secondaryLabelColor;
    NSTextField *name = label(row.name, 13, NSFontWeightMedium, color);
    [self addLine:line(symbol(@"desktopcomputer", 16, color),
                       stack(NSUserInterfaceLayoutOrientationVertical, 2, @[
                           name, label(row.detail, 11, NSFontWeightRegular, NSColor.secondaryLabelColor)
                       ]),
                       button)];
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    [self refresh]; // back from System Settings, for instance
}

- (void)windowWillClose:(NSNotification *)notification {
    _window.delegate = nil;
    _window = nil;
    _dot = nil;
    _title = _detail = nil;
    _rows = nil;
    _permission = nil;
    _largeText = _openAtLogin = nil;
    [self.delegate windowDidClose];
}

- (void)pressPC:(NSButton *)sender {
    [self.delegate windowDidPressPC:sender.identifier];
}

- (void)pressPermission {
    [self.delegate windowDidPressPermission];
}

- (void)pressAddress {
    [self.delegate windowDidPressConnectByAddress];
}

- (void)toggleLargeText {
    [self.delegate windowDidToggleLargeText];
}

- (void)toggleOpenAtLogin {
    [self.delegate windowDidToggleOpenAtLogin];
}

@end
