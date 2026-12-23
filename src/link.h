// The Mac side of docs/protocol.md: an encrypted connection to one PC.
#import <Foundation/Foundation.h>
#import <Network/Network.h>

typedef struct {
    uint32_t width, height;
    double hz;
} MonitorMode;

// What the Mac remembers about a PC once paired.
@interface Pairing : NSObject
@property(nonatomic, copy) NSData *fingerprint; // SHA-256 of the PC's certificate
@property(nonatomic, copy) NSData *token;
@property(nonatomic, readonly) NSString *pcID; // same as the "id" the PC advertises
@end

typedef NS_ENUM(NSInteger, LinkEnd) {
    LinkEndLost,     // network trouble or PC gone: worth retrying
    LinkEndByPC,     // the user closed the video on the PC
    LinkEndRefused,  // needs the user: not paired, wrong code, wrong version...
};

@class Link;

// Called on the main queue, and never after -close.
@protocol LinkDelegate <NSObject>
- (void)linkNeedsCode:(Link *)link; // answer with -submitCode: or -close
- (void)link:(Link *)link didPair:(Pairing *)pairing;
- (void)link:(Link *)link didAcceptWithMonitor:(MonitorMode)monitor;
- (void)link:(Link *)link didEnd:(LinkEnd)end message:(NSString *)message;
@end

@interface Link : NSObject
@property(nonatomic, weak) id<LinkDelegate> delegate;
// pairing is nil for an unknown PC. mayPair: the user asked for this connection,
// so the PC may show a code.
- (instancetype)initWithEndpoint:(nw_endpoint_t)endpoint
                         pairing:(Pairing *)pairing
                         mayPair:(BOOL)mayPair
                         macName:(NSString *)macName;
- (void)start;
- (void)submitCode:(NSString *)code; // six digits
// onAck runs on a private queue once the PC has handed the frame to its player.
- (void)sendFrame:(NSData *)frame onAck:(void (^)(void))onAck;
- (void)close;
@end
