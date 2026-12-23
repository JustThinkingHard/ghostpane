// The Mac app's window: connection state, PCs, and settings.
#import <AppKit/AppKit.h>

typedef NS_ENUM(NSInteger, WindowLevel) { WindowIdle, WindowBusy, WindowConnected };

// One PC in the list.
@interface PCRow : NSObject
@property(nonatomic, copy) NSString *key, *name, *detail, *button; // no button when nil
@end

// Everything the window shows.
@interface WindowState : NSObject
@property(nonatomic) WindowLevel level;
@property(nonatomic, copy) NSString *title, *detail;
@property(nonatomic, copy) NSArray<PCRow *> *rows;
@property(nonatomic) BOOL needsPermission, largeText, openAtLogin;
@end

@protocol StatusWindowDelegate <NSObject>
- (WindowState *)windowState;
- (void)windowDidPressPC:(NSString *)key;
- (void)windowDidPressPermission;
- (void)windowDidPressConnectByAddress;
- (void)windowDidToggleLargeText;
- (void)windowDidToggleOpenAtLogin;
- (void)windowDidClose;
@end

@interface StatusWindow : NSObject
@property(nonatomic, weak) id<StatusWindowDelegate> delegate;
@property(nonatomic, readonly) NSWindow *window; // nil while closed
- (void)show;
- (void)refresh; // does nothing while closed
@end
