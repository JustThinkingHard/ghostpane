#import "link.h"
#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>

enum { VERSION = 2, DIGITS = 6 };
enum { HELLO = 1, STATUS, COMMIT, REVEAL, TOKEN, MODE, FRAME, ACK, BYE };
enum { ACCEPTED, ENTER_CODE, NOT_PAIRED, BUSY, LOCKED, WRONG_CODE, WRONG_VERSION };

static const double CONNECT_TIMEOUT = 10; // until the PC's first answer
static const double ACK_TIMEOUT = 8;

static NSData *sha256(NSData *data) {
    NSMutableData *hash = [NSMutableData dataWithLength:CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash.mutableBytes);
    return hash;
}

static NSData *randomBytes(size_t count) {
    NSMutableData *data = [NSMutableData dataWithLength:count];
    arc4random_buf(data.mutableBytes, count);
    return data;
}

static uint32_t readU32(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

@implementation Pairing
- (NSString *)pcID {
    NSMutableString *s = [NSMutableString string];
    const uint8_t *p = self.fingerprint.bytes;
    for (int i = 0; i < 8; i++) [s appendFormat:@"%02x", p[i]];
    return s;
}
@end

@implementation Link {
    dispatch_queue_t _queue; // owns all the state below
    nw_connection_t _connection;
    dispatch_source_t _timer;
    Pairing *_pairing;
    NSString *_macName;
    BOOL _mayPair, _ended, _accepted, _greeted;
    NSData *_fingerprint; // of the certificate actually presented
    BOOL _wrongCertificate;
    double _deadline; // 0 when nothing is expected from the PC

    NSString *_code; // while pairing
    int _round;
    NSData *_nonce, *_pcCommit;
    BOOL _codeRequested;

    NSMutableArray<void (^)(void)> *_acks;
}

- (instancetype)initWithEndpoint:(nw_endpoint_t)endpoint
                         pairing:(Pairing *)pairing
                         mayPair:(BOOL)mayPair
                         macName:(NSString *)macName {
    if ((self = [super init])) {
        _queue = dispatch_queue_create(
            "ghostpane.link", dispatch_queue_attr_make_with_qos_class(
                                  DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
        _pairing = pairing;
        _mayPair = mayPair;
        _macName = [macName copy];
        _acks = [NSMutableArray array];

        __weak Link *weakSelf = self;
        dispatch_queue_t queue = _queue;
        nw_parameters_t parameters = nw_parameters_create_secure_tcp(
            ^(nw_protocol_options_t tls) {
                sec_protocol_options_t o = nw_tls_copy_sec_protocol_options(tls);
                sec_protocol_options_set_min_tls_protocol_version(o, tls_protocol_version_TLSv12);
                // A resumed session would skip the certificate check.
                sec_protocol_options_set_tls_resumption_enabled(o, false);
                sec_protocol_options_set_verify_block(
                    o,
                    ^(sec_protocol_metadata_t metadata, sec_trust_t trust,
                      sec_protocol_verify_complete_t complete) {
                        complete([weakSelf checkCertificate:trust]);
                    },
                    queue);
            },
            ^(nw_protocol_options_t tcp) {
                nw_tcp_options_set_no_delay(tcp, true);
            });
        nw_parameters_set_service_class(parameters, nw_service_class_interactive_video);
        _connection = nw_connection_create(endpoint, parameters);
        nw_connection_set_queue(_connection, _queue);
    }
    return self;
}

static double now(void) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9;
}

// A paired PC must present the pinned certificate. For an unknown one, the
// certificate is proved by the pairing code.
- (BOOL)checkCertificate:(sec_trust_t)secTrust {
    SecTrustRef trust = sec_trust_copy_ref(secTrust);
    NSArray *chain = CFBridgingRelease(SecTrustCopyCertificateChain(trust));
    CFRelease(trust);
    if (!chain.count) return NO;
    NSData *der =
        CFBridgingRelease(SecCertificateCopyData((__bridge SecCertificateRef)chain.firstObject));
    _fingerprint = sha256(der);
    _wrongCertificate = _pairing && ![_pairing.fingerprint isEqual:_fingerprint];
    return !_wrongCertificate;
}

#pragma mark - Life cycle

- (void)start {
    __weak Link *weakSelf = self;
    dispatch_async(_queue, ^{
        if (self->_ended) return;
        self->_deadline = now() + CONNECT_TIMEOUT;
        self->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_queue);
        dispatch_source_set_timer(self->_timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 2, NSEC_PER_SEC / 10);
        dispatch_source_set_event_handler(self->_timer, ^{ [weakSelf checkDeadline]; });
        dispatch_resume(self->_timer);
        nw_connection_set_state_changed_handler(self->_connection, ^(nw_connection_state_t state,
                                                                     nw_error_t error) {
            [weakSelf connectionChanged:state error:error];
        });
        nw_connection_start(self->_connection);
    });
}

- (void)checkDeadline {
    if (_deadline && now() > _deadline)
        [self end:LinkEndLost message:_accepted ? @"The PC stopped responding." : @"The PC does not answer."];
}

- (void)connectionChanged:(nw_connection_state_t)state error:(nw_error_t)error {
    if (_ended) return;
    if (state == nw_connection_state_ready && !_greeted) {
        _greeted = YES;
        NSMutableData *hello = [NSMutableData data];
        uint8_t head[] = {VERSION, _mayPair};
        [hello appendBytes:head length:sizeof head];
        [hello appendData:_pairing ? _pairing.token : [NSMutableData dataWithLength:32]];
        NSString *name = _macName.length > 64 ? [_macName substringToIndex:64] : _macName;
        [hello appendData:[name dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES]];
        [self send:HELLO payload:hello];
        [self receiveHeader];
    } else if (state == nw_connection_state_failed || state == nw_connection_state_waiting) {
        // "Waiting" means unreachable for now; the caller decides when to retry.
        if (_wrongCertificate)
            [self end:LinkEndRefused
                message:@"This is not the PC you paired with: its identity has changed. If Ghostpane was "
                        @"reinstalled there, forget this PC and pair again."];
        else
            [self end:LinkEndLost message:@"Could not reach the PC."];
    }
}

- (void)end:(LinkEnd)end message:(NSString *)message {
    if (_ended) return;
    [self shutDown];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate link:self didEnd:end message:message];
    });
}

- (void)shutDown {
    _ended = YES;
    if (_timer) dispatch_source_cancel(_timer);
    [_acks removeAllObjects];
    nw_connection_cancel(_connection);
}

- (void)close {
    self.delegate = nil;
    dispatch_async(_queue, ^{
        if (!self->_ended) [self shutDown];
    });
}

- (void)notify:(void (^)(id<LinkDelegate>))block {
    dispatch_async(dispatch_get_main_queue(), ^{
        id<LinkDelegate> delegate = self.delegate;
        if (delegate) block(delegate);
    });
}

#pragma mark - Messages

- (void)send:(uint8_t)type payload:(NSData *)payload {
    uint32_t n = (uint32_t)payload.length;
    uint8_t header[] = {type, (uint8_t)(n >> 24), (uint8_t)(n >> 16), (uint8_t)(n >> 8), (uint8_t)n};
    dispatch_data_t head = dispatch_data_create(header, sizeof header, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    CFTypeRef owner = CFBridgingRetain(payload); // released with the data, which is not copied
    dispatch_data_t body =
        dispatch_data_create(payload.bytes, payload.length, _queue, ^{ CFRelease(owner); });
    __weak Link *weakSelf = self;
    nw_connection_send(_connection, dispatch_data_create_concat(head, body),
                       NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, false, ^(nw_error_t error) {
                           if (error) [weakSelf lost];
                       });
}

- (void)lost {
    [self end:LinkEndLost message:@"The connection to the PC was lost."];
}

- (void)receive:(uint32_t)count then:(void (^)(const uint8_t *))block {
    if (count == 0) {
        block(NULL);
        return;
    }
    nw_connection_receive(_connection, count, count,
                          ^(dispatch_data_t content, nw_content_context_t context, bool complete,
                            nw_error_t error) {
                              if (self->_ended) return;
                              if (!content || dispatch_data_get_size(content) != count) {
                                  [self lost];
                                  return;
                              }
                              const void *bytes = NULL;
                              dispatch_data_t map = dispatch_data_create_map(content, &bytes, NULL);
                              block(bytes);
                              (void)map; // keeps bytes alive
                          });
}

- (void)receiveHeader {
    [self receive:5 then:^(const uint8_t *h) {
        uint8_t type = h[0];
        uint32_t length = readU32(h + 1);
        if (length > 64) { // The PC only sends short messages.
            [self lost];
            return;
        }
        [self receive:length then:^(const uint8_t *payload) {
            NSData *data = length ? [NSData dataWithBytes:payload length:length] : [NSData data];
            if (![self handle:type payload:data]) [self lost];
            if (!self->_ended) [self receiveHeader];
        }];
    }];
}

// Returns NO on anything the protocol does not allow at this point.
- (BOOL)handle:(uint8_t)type payload:(NSData *)data {
    const uint8_t *p = data.bytes;
    switch (type) {
    case STATUS: return data.length == 1 && [self handleStatus:p[0]];
    case COMMIT:
        if (data.length != 32 || !_nonce || _pcCommit) return NO;
        _pcCommit = data;
        [self send:REVEAL payload:_nonce];
        return YES;
    case REVEAL: return data.length == 32 && _pcCommit && [self handleReveal:data];
    case TOKEN: {
        if (data.length != 32 || !_code || _round != DIGITS || _pairing) return NO;
        Pairing *pairing = [[Pairing alloc] init];
        pairing.fingerprint = _fingerprint;
        pairing.token = data;
        _pairing = pairing;
        [self notify:^(id<LinkDelegate> d) { [d link:self didPair:pairing]; }];
        return YES;
    }
    case MODE: {
        if (data.length != 12 || !_accepted) return NO;
        MonitorMode mode = {readU32(p), readU32(p + 4), readU32(p + 8) / 1000.0};
        _deadline = 0;
        [self notify:^(id<LinkDelegate> d) { [d link:self didAcceptWithMonitor:mode]; }];
        return YES;
    }
    case ACK: {
        void (^ack)(void) = _acks.firstObject;
        if (!ack) return NO;
        [_acks removeObjectAtIndex:0];
        _deadline = _acks.count ? now() + ACK_TIMEOUT : 0;
        ack();
        return YES;
    }
    case BYE:
        if (data.length != 1) return NO;
        if (p[0] == 1)
            [self end:LinkEndByPC message:@"The video was closed on the PC."];
        else
            [self end:LinkEndRefused message:@"The PC could not play the video."];
        return YES;
    default: return NO;
    }
}

- (BOOL)handleStatus:(uint8_t)status {
    switch (status) {
    case ACCEPTED:
        // Without a pairing, the certificate has not been proved.
        if (!_pairing) return NO;
        _accepted = YES;
        return YES;
    case ENTER_CODE: {
        if (!_mayPair || _codeRequested) return NO;
        _codeRequested = YES;
        _pairing = nil; // the PC has forgotten this Mac
        _deadline = 0;  // the PC limits how long the user can take
        [self notify:^(id<LinkDelegate> d) { [d linkNeedsCode:self]; }];
        return YES;
    }
    case NOT_PAIRED:
        [self end:LinkEndRefused message:@"This PC does not know this Mac any more. Connect again to pair."];
        return YES;
    case BUSY:
        [self end:LinkEndRefused message:@"The PC is already in use by another Mac."];
        return YES;
    case LOCKED:
        [self end:LinkEndRefused message:@"Too many failed pairings. Try again in five minutes."];
        return YES;
    case WRONG_CODE:
        [self end:LinkEndRefused message:@"Wrong code. Connect again to get a new one."];
        return YES;
    case WRONG_VERSION:
        [self end:LinkEndRefused message:@"The PC runs another version of Ghostpane. Update both."];
        return YES;
    default: return NO;
    }
}

#pragma mark - Pairing

- (void)submitCode:(NSString *)code {
    dispatch_async(_queue, ^{
        if (self->_ended || !self->_codeRequested || self->_code || code.length != DIGITS) return;
        self->_code = [code copy];
        self->_deadline = now() + CONNECT_TIMEOUT;
        [self startRound];
    });
}

- (NSData *)commitWithNonce:(NSData *)nonce role:(char)role {
    uint8_t head[] = {(uint8_t)role, (uint8_t)_round, (uint8_t)([_code characterAtIndex:(NSUInteger)_round] - '0')};
    NSMutableData *message = [NSMutableData dataWithBytes:head length:sizeof head];
    [message appendData:_fingerprint];
    NSMutableData *mac = [NSMutableData dataWithLength:CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, nonce.bytes, nonce.length, message.bytes, message.length, mac.mutableBytes);
    return mac;
}

- (void)startRound {
    _nonce = randomBytes(32);
    _pcCommit = nil;
    [self send:COMMIT payload:[self commitWithNonce:_nonce role:'M']];
}

- (BOOL)handleReveal:(NSData *)nonce {
    if (![[self commitWithNonce:nonce role:'P'] isEqual:_pcCommit]) {
        // The PC accepted our digit but does not know its own: an impostor.
        [self end:LinkEndRefused message:@"Pairing failed: this PC could not prove its identity."];
        return YES;
    }
    _nonce = _pcCommit = nil;
    if (++_round < DIGITS) [self startRound];
    return YES;
}

#pragma mark - Frames

- (void)sendFrame:(NSData *)frame onAck:(void (^)(void))onAck {
    dispatch_async(_queue, ^{
        if (self->_ended || !self->_accepted) return;
        if (!self->_acks.count) self->_deadline = now() + ACK_TIMEOUT;
        [self->_acks addObject:[onAck copy]];
        [self send:FRAME payload:frame];
    });
}

@end
