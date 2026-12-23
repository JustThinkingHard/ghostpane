// The menu bar app: finds PCs, and keeps the chosen one connected.
#import "display.h"
#import "link.h"
#import "stream.h"
#import "window.h"
#import <AppKit/AppKit.h>
#import <ServiceManagement/ServiceManagement.h>

static const char SERVICE[] = "_ghostpane._tcp";
static NSString *const DEFAULT_PORT = @"47800";
static NSString *const TARGET = @"target";   // the PC to stay connected to
static NSString *const LARGE_TEXT = @"largeText";
static NSString *const SHOW_WINDOW = @"io.github.justthinkinghard.ghostpane.show";
static const double KEEP_DISPLAY = 15; // seconds the display outlives a lost connection
static const double BITRATE = 50;      // Mb/s

// A PC to connect to: found on the network, or typed as "host" or "host:port".
@interface PC : NSObject
@property(nonatomic, copy) NSString *key;  // the PC's id, or the typed address
@property(nonatomic, copy) NSString *name;
@property(nonatomic, strong) nw_endpoint_t endpoint; // nil while not visible
@end
@implementation PC
@end

// Runs a block that may open a modal alert. Not through the main queue, which
// is not reentrant: nothing else on it would run until the alert closes.
static void later(void (^block)(void)) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, block);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

@interface App : NSObject <NSApplicationDelegate, NSMenuDelegate, LinkDelegate, StatusWindowDelegate>
@end

@implementation App {
    NSStatusItem *_item;
    nw_browser_t _browser;
    NSMutableDictionary<NSString *, PC *> *_found; // by key
    NSMutableDictionary<NSString *, NSDictionary *> *_pairings; // key -> name, fingerprint, token

    PC *_target; // nil when the user does not want a connection
    Link *_link;
    VirtualDisplay *_display;
    Streamer *_streamer;
    MonitorMode _monitor;
    NSString *_status;
    BOOL _connected, _asleep;
    int _failures;       // connection attempts in a row
    int _streamFailures; // in a row, reset once frames get through
    NSTimer *_retry, *_dropDisplay;
    NSAlert *_codeAlert;
    StatusWindow *_window;
    NSString *_stats; // while connected
}

#pragma mark - Start and stop

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSString *me = NSBundle.mainBundle.bundleIdentifier;
    if (me && [NSRunningApplication runningApplicationsWithBundleIdentifier:me].count > 1) {
        [NSDistributedNotificationCenter.defaultCenter postNotificationName:SHOW_WINDOW
                                                                     object:nil
                                                                   userInfo:nil
                                                         deliverImmediately:YES];
        [NSApp terminate:nil];
        return;
    }
    _found = [NSMutableDictionary dictionary];
    [self loadPairings];
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    _item.menu = [[NSMenu alloc] init];
    _item.menu.delegate = self;
    _item.menu.autoenablesItems = NO;
    _window = [[StatusWindow alloc] init];
    _window.delegate = self;
    [self setStatus:nil];
    [self startBrowsing];
    [NSDistributedNotificationCenter.defaultCenter addObserver:self
                                                      selector:@selector(showWindow)
                                                          name:SHOW_WINDOW
                                                        object:nil
                                            suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];

    NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
    [center addObserver:self selector:@selector(willSleep) name:NSWorkspaceWillSleepNotification object:nil];
    [center addObserver:self selector:@selector(didWake) name:NSWorkspaceDidWakeNotification object:nil];

    // Without this, App Nap would slow down an app with no window.
    [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep |
                                                        NSActivityLatencyCritical
                                                 reason:@"Streaming a display"];

    NSString *last = [NSUserDefaults.standardUserDefaults stringForKey:TARGET];
    if (last && _pairings[last]) {
        _target = [self pcForKey:last];
        [self connectMayPair:NO];
    }
    if (![self openedAtLogin]) [self showWindow];
}

- (BOOL)openedAtLogin {
    NSAppleEventDescriptor *event = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    return event.eventID == kAEOpenApplication &&
           [event paramDescriptorForKeyword:keyAEPropData].enumCodeValue == keyAELaunchedAsLogInItem;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    [self showWindow];
    return NO;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    [self disconnectKeepingDisplay:NO];
}

- (void)willSleep {
    _asleep = YES;
    [self disconnectKeepingDisplay:YES];
}

- (void)didWake {
    _asleep = NO;
    _failures = 0;
    if (_target) [self connectMayPair:NO];
}

#pragma mark - Pairings

// A file rather than the keychain, which asks for a password each time an app
// without a paid signature is updated. Readable by this user only.
- (NSString *)pairingsPath {
    NSString *folder = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)
                            .firstObject stringByAppendingPathComponent:@"Ghostpane"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder
                            withIntermediateDirectories:YES
                                             attributes:@{NSFilePosixPermissions : @0700}
                                                  error:nil];
    return [folder stringByAppendingPathComponent:@"pairings.plist"];
}

- (void)loadPairings {
    _pairings = [NSMutableDictionary dictionary];
    NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:self.pairingsPath];
    for (NSString *key in saved) {
        NSDictionary *p = saved[key];
        if ([p isKindOfClass:NSDictionary.class] && [p[@"name"] isKindOfClass:NSString.class] &&
            [p[@"fingerprint"] isKindOfClass:NSData.class] && [p[@"fingerprint"] length] == 32 &&
            [p[@"token"] isKindOfClass:NSData.class] && [p[@"token"] length] == 32)
            _pairings[key] = p;
    }
}

- (void)savePairings {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:_pairings
                                                              format:NSPropertyListXMLFormat_v1_0
                                                             options:0
                                                               error:nil];
    NSError *error = nil;
    if (![data writeToFile:self.pairingsPath options:NSDataWritingAtomic error:&error] ||
        ![NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions : @0600}
                                        ofItemAtPath:self.pairingsPath
                                               error:&error])
        [self alert:@"The pairing could not be saved." details:error.localizedDescription];
}

#pragma mark - Finding PCs

- (void)startBrowsing {
    nw_browse_descriptor_t descriptor = nw_browse_descriptor_create_bonjour_service(SERVICE, NULL);
    nw_browse_descriptor_set_include_txt_record(descriptor, true);
    _browser = nw_browser_create(descriptor, nw_parameters_create());
    nw_browser_set_queue(_browser, dispatch_get_main_queue());
    nw_browser_set_browse_results_changed_handler(
        _browser, ^(nw_browse_result_t old, nw_browse_result_t new, bool batchComplete) {
            // A PC seen on two interfaces, or whose record changes, comes as
            // several results: remove, then add.
            PC *gone = old ? [self pcFromResult:old] : nil;
            PC *here = new ? [self pcFromResult:new] : nil;
            if (gone && !here) [self->_found removeObjectForKey:gone.key];
            if (here) {
                self->_found[here.key] = here;
                if ([self->_target.key isEqual:here.key]) {
                    self->_target = here;
                    if (!self->_link && self->_retry) [self retryNow]; // it is back
                }
            }
            [self->_window refresh];
        });
    __weak App *weakSelf = self;
    nw_browser_set_state_changed_handler(_browser, ^(nw_browser_state_t state, nw_error_t error) {
        if (state != nw_browser_state_failed) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(),
                       ^{ [weakSelf startBrowsing]; });
    });
    nw_browser_start(_browser);
}

- (PC *)pcFromResult:(nw_browse_result_t)result {
    nw_endpoint_t endpoint = nw_browse_result_copy_endpoint(result);
    const char *name = nw_endpoint_get_bonjour_service_name(endpoint);
    __block NSString *identifier = nil;
    nw_txt_record_t txt = nw_browse_result_copy_txt_record_object(result);
    if (txt)
        nw_txt_record_access_key(txt, "id", ^bool(const char *key, nw_txt_record_find_key_t found,
                                                  const uint8_t *value, size_t length) {
            if (found == nw_txt_record_find_key_non_empty_value && length <= 64)
                identifier = [[NSString alloc] initWithBytes:value length:length encoding:NSUTF8StringEncoding];
            return true;
        });
    if (!name || !identifier) return nil;
    PC *pc = [[PC alloc] init];
    pc.key = identifier;
    pc.name = @(name);
    pc.endpoint = endpoint;
    return pc;
}

// Splits "host", "host:port", "[ipv6]:port" and bare IPv6 addresses.
static nw_endpoint_t endpointFromAddress(NSString *address) {
    NSString *host = address, *port = DEFAULT_PORT;
    NSRange colon = [address rangeOfString:@":" options:NSBackwardsSearch];
    BOOL bracketed = [address hasPrefix:@"["];
    BOOL one = colon.location != NSNotFound && [address rangeOfString:@":"].location == colon.location;
    if (one || (bracketed && [address rangeOfString:@"]:"].location != NSNotFound)) {
        host = [address substringToIndex:colon.location];
        port = [address substringFromIndex:colon.location + 1];
    }
    host = [host stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"[]"]];
    if (!host.length || port.integerValue < 1 || port.integerValue > 65535) return nil;
    return nw_endpoint_create_host(host.UTF8String, @(port.integerValue).stringValue.UTF8String);
}

- (PC *)pcForKey:(NSString *)key {
    if (_found[key]) return _found[key];
    PC *pc = [[PC alloc] init];
    pc.key = key;
    pc.name = _pairings[key][@"name"] ?: key;
    if (_pairings[key] ? [_pairings[key][@"typed"] boolValue] : YES) pc.endpoint = endpointFromAddress(key);
    return pc;
}

#pragma mark - Connection

- (void)chooseTarget:(PC *)pc {
    [self disconnectKeepingDisplay:NO];
    _target = pc;
    _failures = 0;
    if (!CGPreflightScreenCaptureAccess()) {
        _target = nil;
        [self askForScreenRecording];
        return;
    }
    [self connectMayPair:YES];
}

- (void)forgetTarget {
    _target = nil;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:TARGET];
    [self disconnectKeepingDisplay:NO];
}

- (void)connectMayPair:(BOOL)mayPair {
    [self closeLink];
    [_retry invalidate];
    _retry = nil;
    if (_asleep || !_target) return;
    if (!_target.endpoint) {
        // Found later by the browser, which then retries at once.
        [self setStatus:[NSString stringWithFormat:@"Looking for %@…", _target.name]];
        [self retryLater];
        return;
    }
    [self setStatus:[NSString stringWithFormat:@"Connecting to %@…", _target.name]];
    Pairing *pairing = nil;
    NSDictionary *saved = _pairings[_target.key];
    if (saved) {
        pairing = [[Pairing alloc] init];
        pairing.fingerprint = saved[@"fingerprint"];
        pairing.token = saved[@"token"];
    }
    _link = [[Link alloc] initWithEndpoint:_target.endpoint
                                   pairing:pairing
                                   mayPair:mayPair
                                   macName:NSHost.currentHost.localizedName ?: @"Mac"];
    _link.delegate = self;
    [_link start];
}

- (void)retryLater {
    static const double DELAYS[] = {0.5, 1, 2, 5};
    double delay = DELAYS[MIN(_failures, 3)];
    _failures++;
    [_retry invalidate];
    _retry = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *t) { [self retryNow]; }];
}

- (void)retryNow {
    if (_target) [self connectMayPair:NO];
}

- (void)closeLink {
    if (_codeAlert) {
        [NSApp stopModalWithCode:NSModalResponseAbort];
        // The modal loop only notices at its next event.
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
    [_streamer stop];
    _streamer = nil;
    [_link close];
    _link = nil;
    _connected = NO;
}

// Keeping the display through a short interruption leaves windows in place.
- (void)disconnectKeepingDisplay:(BOOL)keep {
    [self closeLink];
    [_retry invalidate];
    _retry = nil;
    [_dropDisplay invalidate];
    _dropDisplay = nil;
    if (!keep) {
        [_display invalidate];
        _display = nil;
        [self setStatus:nil];
    } else if (_display) {
        _dropDisplay = [NSTimer scheduledTimerWithTimeInterval:KEEP_DISPLAY repeats:NO block:^(NSTimer *t) {
            [self->_display invalidate];
            self->_display = nil;
        }];
    }
}

- (void)linkNeedsCode:(Link *)link {
    later(^{ [self askForCode:link]; });
}

- (void)askForCode:(Link *)link {
    if (link != _link) return;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"Enter the code shown on %@", _target.name];
    alert.informativeText = @"You only need to do this once.";
    [alert addButtonWithTitle:@"Pair"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *field = [NSTextField textFieldWithString:@""];
    field.frame = NSMakeRect(0, 0, 200, 32);
    field.font = [NSFont monospacedDigitSystemFontOfSize:20 weight:NSFontWeightMedium];
    field.alignment = NSTextAlignmentCenter;
    field.placeholderString = @"000000";
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    [NSApp activateIgnoringOtherApps:YES];
    while (link == _link) {
        _codeAlert = alert;
        NSModalResponse response = [alert runModal]; // aborted if the connection ends
        _codeAlert = nil;
        if (response == NSAlertSecondButtonReturn) {
            [self forgetTarget];
            return;
        }
        if (response != NSAlertFirstButtonReturn) return;
        NSString *code = [[field.stringValue componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
            componentsJoinedByString:@""];
        if ([code rangeOfString:@"^[0-9]{6}$" options:NSRegularExpressionSearch].location != NSNotFound) {
            [link submitCode:code];
            return;
        }
        alert.informativeText = @"The code has six digits.";
    }
}

- (void)link:(Link *)link didPair:(Pairing *)pairing {
    if (link != _link) return;
    _pairings[_target.key] = @{
        @"name" : _target.name,
        @"fingerprint" : pairing.fingerprint,
        @"token" : pairing.token,
        @"typed" : @(_found[_target.key] == nil),
    };
    [self savePairings];
    [_window refresh];
}

- (BOOL)largeTextFor:(MonitorMode)monitor {
    NSNumber *choice = [NSUserDefaults.standardUserDefaults objectForKey:LARGE_TEXT];
    return choice ? choice.boolValue : monitor.height >= 2000; // 4K
}

- (void)link:(Link *)link didAcceptWithMonitor:(MonitorMode)monitor {
    if (link != _link) return;
    // Video needs even dimensions, and Retina needs even points too.
    BOOL large = [self largeTextFor:monitor];
    uint32_t multiple = large ? 4 : 2;
    DisplayMode mode = {monitor.width / multiple * multiple, monitor.height / multiple * multiple,
                        MIN(monitor.hz, 240), large};
    if (mode.width < 640 || mode.height < 480 || mode.width > 8192 || mode.height > 8192 || !(mode.hz >= 20)) {
        [self link:link didEnd:LinkEndRefused message:@"The PC's monitor mode is not supported."];
        return;
    }
    _monitor = monitor;
    _failures = 0;
    [NSUserDefaults.standardUserDefaults setObject:_target.key forKey:TARGET];
    [_dropDisplay invalidate];
    _dropDisplay = nil;

    DisplayMode old = _display.mode;
    if (_display.displayID && old.width == mode.width && old.height == mode.height && old.hz == mode.hz &&
        old.hidpi == mode.hidpi) {
        [self startStreaming];
        return;
    }
    [_display invalidate];
    __weak App *weakSelf = self;
    _display = [[VirtualDisplay alloc] initWithMode:mode handler:^(NSString *error) {
        if (error)
            [weakSelf displayFailed:error];
        else
            [weakSelf startStreaming];
    }];
}

- (void)displayFailed:(NSString *)error {
    _display = nil;
    [self stopWithAlert:error];
}

- (void)startStreaming {
    if (!_link || _streamer) return;
    DisplayMode mode = _display.mode;
    StreamOptions options = {.width = mode.width, .height = mode.height, .fps = mode.hz, .mbps = BITRATE,
                             // For the tests: launch with "-testPattern YES".
                             .testPattern = [NSUserDefaults.standardUserDefaults boolForKey:@"testPattern"]};
    __weak App *weakSelf = self;
    _streamer = [[Streamer alloc] initWithLink:_link options:options onFailure:^(NSString *message) {
        [weakSelf streamFailed:message];
    }];
    NSString *name = _target.name;
    _streamer.onStats = ^(StreamStats s) {
        App *app = weakSelf;
        if (!app) return;
        if (s.fps > 0) app->_streamFailures = 0;
        if (app->_connected)
            app->_stats = [NSString stringWithFormat:@"%.0f fps · %.0f ms delay", s.fps, s.latency * 1000];
        [app->_window refresh];
    };
    _connected = YES;
    _stats = nil;
    [self setStatus:[NSString stringWithFormat:@"Connected to %@", name]];
    [_streamer startWithDisplay:_display.displayID];
}

- (void)streamFailed:(NSString *)message {
    if (!CGPreflightScreenCaptureAccess()) {
        [self forgetTarget];
        [self askForScreenRecording];
        return;
    }
    // Capture also stops when displays are rearranged or turned off: start
    // over, unless it keeps failing.
    if (++_streamFailures >= 4) {
        _streamFailures = 0;
        [self stopWithAlert:message];
        return;
    }
    [self disconnectKeepingDisplay:NO];
    [self setStatus:@"Restarting…"];
    [self retryLater];
}

- (void)link:(Link *)link didEnd:(LinkEnd)end message:(NSString *)message {
    if (link != _link) return;
    if (end == LinkEndLost && _pairings[_target.key]) {
        [self disconnectKeepingDisplay:YES];
        [self setStatus:[NSString stringWithFormat:@"Reconnecting to %@…", _target.name]];
        [self retryLater];
    } else if (end == LinkEndByPC) {
        [self forgetTarget];
    } else {
        [self stopWithAlert:message];
    }
}

- (void)stopWithAlert:(NSString *)message {
    [self forgetTarget];
    [self alert:@"Ghostpane stopped" details:message];
}

#pragma mark - Interface

- (void)showWindow {
    [_window show];
}

- (WindowState *)windowState {
    WindowState *s = [[WindowState alloc] init];
    s.level = _connected ? WindowConnected : _target ? WindowBusy : WindowIdle;
    s.title = _status ?: @"Not connected";
    if (_connected) {
        DisplayMode mode = _display.mode;
        s.detail = [NSString stringWithFormat:@"%u × %u at %.0f Hz%@", mode.width, mode.height, mode.hz,
                                              _stats ? [@" · " stringByAppendingString:_stats] : @""];
    } else {
        s.detail = _target ? @"This can take a few seconds." : @"Choose a PC to extend your screen to.";
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (PC *pc in [self knownPCs]) {
        BOOL current = [pc.key isEqual:_target.key], paired = _pairings[pc.key] != nil;
        PCRow *row = [[PCRow alloc] init];
        row.key = pc.key;
        row.name = pc.name;
        row.detail = current && _connected ? @"Connected"
                     : current             ? @"Connecting…"
                     : !pc.endpoint        ? @"Paired, not on the network"
                     : paired              ? (_found[pc.key] ? @"Paired, ready to connect" : @"Paired, added by address")
                                           : @"New: needs a code";
        row.button = current ? (_connected ? @"Disconnect" : @"Cancel") : pc.endpoint ? @"Connect" : nil;
        [rows addObject:row];
    }
    s.rows = rows;
    s.needsPermission = !CGPreflightScreenCaptureAccess();
    s.largeText = [self largeTextFor:_monitor];
    s.openAtLogin = SMAppService.mainAppService.status == SMAppServiceStatusEnabled;
    return s;
}

- (void)windowDidPressPC:(NSString *)key {
    if ([key isEqual:_target.key])
        [self forgetTarget];
    else
        [self chooseTarget:[self pcForKey:key]];
}

- (void)windowDidPressPermission {
    [self askForScreenRecording];
}

- (void)windowDidPressConnectByAddress {
    [self connectByAddress:nil];
}

- (void)windowDidToggleLargeText {
    [self toggleLargeText:nil];
}

- (void)windowDidToggleOpenAtLogin {
    [self toggleLogin:nil];
}

// Closing the window quits. Opened at login, the app has no window and stays
// in the menu bar.
- (void)windowDidClose {
    [NSApp terminate:nil];
}

// Those on the network, then the paired ones that are not.
- (NSArray<PC *> *)knownPCs {
    NSMutableDictionary<NSString *, PC *> *pcs = [_found mutableCopy];
    for (NSString *key in _pairings)
        if (!pcs[key]) pcs[key] = [self pcForKey:key];
    if (_target && !pcs[_target.key]) pcs[_target.key] = _target; // an address being tried
    return [pcs.allValues sortedArrayUsingComparator:^NSComparisonResult(PC *a, PC *b) {
        if (!a.endpoint != !b.endpoint) return a.endpoint ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedStandardCompare:b.name];
    }];
}

- (void)alert:(NSString *)title details:(NSString *)details {
    later(^{
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = title;
        alert.informativeText = details ?: @"";
        [NSApp activateIgnoringOtherApps:YES];
        [alert runModal];
    });
}

- (void)askForScreenRecording {
    CGRequestScreenCaptureAccess(); // also adds the app to the list in Settings
    later(^{
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Ghostpane needs permission to record the screen";
        alert.informativeText = @"It sends the extra display to your PC. Turn Ghostpane on in Privacy & Security > "
                                @"Screen & System Audio Recording, then reopen it.";
        [alert addButtonWithTitle:@"Open Settings"];
        [alert addButtonWithTitle:@"Not Now"];
        [NSApp activateIgnoringOtherApps:YES];
        if ([alert runModal] == NSAlertFirstButtonReturn)
            [NSWorkspace.sharedWorkspace
                openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?"
                                             @"Privacy_ScreenCapture"]];
    });
}

- (void)setStatus:(NSString *)status {
    _status = status;
    NSString *symbol = _connected ? @"rectangle.on.rectangle.fill" : @"rectangle.on.rectangle";
    _item.button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:@"Ghostpane"];
    _item.button.toolTip = status ?: @"Ghostpane";
    [_window refresh];
}

- (NSMenuItem *)add:(NSString *)title action:(SEL)action to:(NSMenu *)menu {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    item.enabled = action != NULL;
    return item;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    [self add:_status ?: @"Not connected" action:NULL to:menu];
    if (_target) [self add:_connected ? @"Disconnect" : @"Cancel" action:@selector(disconnect:) to:menu];
    [menu addItem:NSMenuItem.separatorItem];
    for (PC *pc in [self knownPCs]) {
        if (!pc.endpoint || [pc.key isEqual:_target.key]) continue;
        [self add:[@"Connect to " stringByAppendingString:pc.name] action:@selector(choose:) to:menu]
            .representedObject = pc.key;
    }
    [self add:@"Open Ghostpane…" action:@selector(showWindow) to:menu];
    if (_pairings.count) [self add:@"Forget Paired PCs…" action:@selector(forgetPairings:) to:menu];
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *quit = [menu addItemWithTitle:@"Quit Ghostpane" action:@selector(terminate:) keyEquivalent:@"q"];
    quit.target = NSApp;
}

- (void)disconnect:(id)sender {
    [self forgetTarget];
}

- (void)choose:(NSMenuItem *)item {
    [self chooseTarget:[self pcForKey:item.representedObject]];
}

- (void)connectByAddress:(id)sender {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Connect by address";
    alert.informativeText = @"For a PC that is not listed. Its address is in the Ghostpane window on the PC.";
    [alert addButtonWithTitle:@"Connect"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *field = [NSTextField textFieldWithString:@""];
    field.frame = NSMakeRect(0, 0, 240, 24);
    field.placeholderString = @"192.168.1.20";
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    [NSApp activateIgnoringOtherApps:YES];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSString *address = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!endpointFromAddress(address)) {
        [self alert:@"This address is not valid." details:nil];
        return;
    }
    [self chooseTarget:[self pcForKey:address]];
}

- (void)toggleLargeText:(id)sender {
    [NSUserDefaults.standardUserDefaults setBool:![self largeTextFor:_monitor] forKey:LARGE_TEXT];
    [_window refresh];
    if (_connected) [self connectMayPair:NO]; // recreates the display
}

- (void)toggleLogin:(id)sender {
    SMAppService *service = SMAppService.mainAppService;
    NSError *error = nil;
    BOOL ok = service.status == SMAppServiceStatusEnabled ? [service unregisterAndReturnError:&error]
                                                          : [service registerAndReturnError:&error];
    if (!ok) [self alert:@"This setting could not be changed." details:error.localizedDescription];
    [_window refresh]; // also puts the box back if it failed
}

- (void)forgetPairings:(id)sender {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Forget all paired PCs?";
    alert.informativeText = @"You will need to enter a code again to connect.";
    [alert addButtonWithTitle:@"Forget"];
    [alert addButtonWithTitle:@"Cancel"];
    [NSApp activateIgnoringOtherApps:YES];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    [self forgetTarget];
    [_pairings removeAllObjects];
    [self savePairings];
    [_window refresh];
}

@end

int main(void) {
    @autoreleasepool {
        static App *app; // NSApplication does not retain its delegate
        app = [[App alloc] init];
        NSApplication.sharedApplication.delegate = app;
        // The menu is never shown, but gives text fields Cmd+V and friends.
        NSMenu *main = [[NSMenu alloc] init], *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
        [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
        [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
        [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
        [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
        [main addItemWithTitle:@"" action:NULL keyEquivalent:@""].submenu = edit;
        NSMenu *window = [[NSMenu alloc] initWithTitle:@"Window"];
        [window addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
        [main addItemWithTitle:@"" action:NULL keyEquivalent:@""].submenu = window;
        NSApp.mainMenu = main;
        [NSApp run];
    }
}
