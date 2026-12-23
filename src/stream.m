#import "stream.h"
#import "net.h"
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <VideoToolbox/VideoToolbox.h>
#include <sys/socket.h>

// Frames being encoded or sent. Beyond this, new frames replace each other
// before encoding, so a slow link lowers the frame rate, never adds latency.
enum { MAX_IN_FLIGHT = 3 };

// A still screen produces no frames. Repeating the last one lets the encoder
// sharpen it, quickly at first, and then tells us if the PC has gone.
enum { FAST_REPEATS = 10 };
static const double FAST_REPEAT_INTERVAL = 1.0 / 60;
static const double SLOW_REPEAT_INTERVAL = 0.1;

static const uint8_t START_CODE[] = {0, 0, 0, 1};
// Access unit delimiter. It opens the next frame, but is sent right after the
// current one: a raw HEVC parser only releases a frame once it sees the next
// one begin, which would otherwise leave the PC one frame behind.
static const uint8_t DELIMITER[] = {0, 0, 0, 1, 0x46, 0x01, 0x50};

static double now(void) {
    return CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
}

@interface Streamer () <SCStreamOutput, SCStreamDelegate>
@end

@implementation Streamer {
    int _fd;
    StreamOptions _o;
    void (^_onFailure)(NSString *);
    dispatch_queue_t _work; // owns all the state below
    dispatch_queue_t _send;
    dispatch_source_t _timer;
    SCStream *_stream;
    VTCompressionSessionRef _encoder;
    CVPixelBufferRef _latest;
    BOOL _dirty; // _latest has not been encoded yet
    BOOL _stopped;
    int _inFlight;
    double _lastEncode;
    int64_t _frameIndex;
    int _repeats; // of _latest
    unsigned _patternIndex;
    NSData *_noise;
    // Statistics
    double _statsStart, _latencySum, _latencyMax;
    unsigned _sent, _skipped;
    size_t _bytes;
}

- (instancetype)initWithSocket:(int)fd
                       options:(StreamOptions)options
                     onFailure:(void (^)(NSString *))onFailure {
    if ((self = [super init])) {
        _fd = fd;
        _o = options;
        _onFailure = onFailure;
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
        _work = dispatch_queue_create("ghostpane.work", attr);
        _send = dispatch_queue_create("ghostpane.send", attr);
    }
    return self;
}

- (void)fail:(NSString *)message {
    dispatch_async(_work, ^{
        if (self->_stopped || !self->_onFailure) return;
        void (^handler)(NSString *) = self->_onFailure;
        self->_onFailure = nil;
        dispatch_async(dispatch_get_main_queue(), ^{ handler(message); });
    });
}

#pragma mark - Start and stop

- (void)startWithDisplay:(CGDirectDisplayID)display {
    dispatch_async(_work, ^{
        if (self->_stopped || ![self createEncoder]) return;
        self->_statsStart = now();
        double interval = self->_o.testPattern ? 1 / self->_o.fps : FAST_REPEAT_INTERVAL;
        self->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0,
                                              DISPATCH_TIMER_STRICT, self->_work);
        dispatch_source_set_timer(self->_timer, DISPATCH_TIME_NOW,
                                  (uint64_t)(interval * NSEC_PER_SEC), 0);
        dispatch_source_set_event_handler(self->_timer, ^{ [self tick]; });
        dispatch_resume(self->_timer);
        if (!self->_o.testPattern) [self startCapture:display attempt:0];
    });
}

- (void)stop {
    shutdown(_fd, SHUT_RDWR); // Unblocks a send in progress.
    dispatch_sync(_work, ^{
        self->_stopped = YES;
        if (self->_timer) dispatch_source_cancel(self->_timer);
        [self->_stream stopCaptureWithCompletionHandler:nil];
        self->_stream = nil;
        if (self->_encoder) {
            VTCompressionSessionInvalidate(self->_encoder);
            CFRelease(self->_encoder);
            self->_encoder = NULL;
        }
        CVPixelBufferRelease(self->_latest);
        self->_latest = NULL;
    });
}

#pragma mark - Capture

- (void)startCapture:(CGDirectDisplayID)display attempt:(int)attempt {
    [SCShareableContent getShareableContentWithCompletionHandler:^(SCShareableContent *content,
                                                                   NSError *error) {
        dispatch_async(self->_work, ^{
            if (self->_stopped) return;
            if (error) {
                [self fail:[@"cannot capture the screen: "
                               stringByAppendingString:error.localizedDescription]];
                return;
            }
            for (SCDisplay *d in content.displays) {
                if (d.displayID == display) {
                    [self captureDisplay:d];
                    return;
                }
            }
            if (attempt >= 20) {
                [self fail:@"ScreenCaptureKit does not see the virtual display"];
                return;
            }
            // A display created moments ago may not be listed yet.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), self->_work, ^{
                if (!self->_stopped) [self startCapture:display attempt:attempt + 1];
            });
        });
    }];
}

- (void)captureDisplay:(SCDisplay *)display {
    SCStreamConfiguration *c = [[SCStreamConfiguration alloc] init];
    c.width = _o.width;
    c.height = _o.height;
    c.minimumFrameInterval = CMTimeMakeWithSeconds(1 / _o.fps, 1000000);
    c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    c.colorMatrix = kCGDisplayStreamYCbCrMatrix_ITU_R_709_2;
    c.colorSpaceName = kCGColorSpaceSRGB;
    c.showsCursor = YES;
    c.queueDepth = 6;
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:@[]];
    _stream = [[SCStream alloc] initWithFilter:filter configuration:c delegate:self];
    NSError *error = nil;
    if (![_stream addStreamOutput:self type:SCStreamOutputTypeScreen sampleHandlerQueue:_work error:&error]) {
        [self fail:[@"cannot capture the screen: " stringByAppendingString:error.localizedDescription]];
        return;
    }
    [_stream startCaptureWithCompletionHandler:^(NSError *startError) {
        if (startError)
            [self fail:[@"cannot capture the screen: "
                           stringByAppendingString:startError.localizedDescription]];
    }];
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    [self fail:[@"screen capture stopped: " stringByAppendingString:error.localizedDescription]];
}

- (void)stream:(SCStream *)stream
    didOutputSampleBuffer:(CMSampleBufferRef)sample
                   ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sample)) return;
    NSArray *attachments =
        (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    // Idle, blank or suspended frames carry no new image.
    NSNumber *status = [attachments.firstObject objectForKey:SCStreamFrameInfoStatus];
    CVPixelBufferRef image = CMSampleBufferGetImageBuffer(sample);
    if (image && status && status.integerValue == SCFrameStatusComplete) [self submit:image];
}

- (void)tick {
    if (_stopped) return;
    if (_o.testPattern) {
        CVPixelBufferRef image = [self createPattern];
        if (image) [self submit:image];
        CVPixelBufferRelease(image);
    } else if (_latest) {
        // The margin absorbs timer jitter.
        double interval = _repeats < FAST_REPEATS ? FAST_REPEAT_INTERVAL : SLOW_REPEAT_INTERVAL;
        if (now() - _lastEncode >= interval * 0.75) [self encodeLatest];
    }
    if (_o.stats) [self printStats];
}

// Grey ramp with a white bar moving across it. The bottom quarter is noise,
// which does not compress and so loads the link up to the requested bitrate.
- (CVPixelBufferRef)createPattern {
    CVPixelBufferRef b = NULL;
    NSDictionary *attributes = @{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    if (CVPixelBufferCreate(NULL, _o.width, _o.height,
                            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            (__bridge CFDictionaryRef)attributes, &b) != kCVReturnSuccess)
        return NULL;
    CVPixelBufferLockBaseAddress(b, 0);
    uint8_t *luma = CVPixelBufferGetBaseAddressOfPlane(b, 0);
    size_t stride = CVPixelBufferGetBytesPerRowOfPlane(b, 0);
    uint32_t bar = _patternIndex++ * 8 % _o.width;
    for (uint32_t x = 0; x < _o.width; x++)
        luma[x] = x >= bar && x < bar + 32 ? 235 : (uint8_t)(16 + 160 * x / _o.width);
    for (uint32_t y = 1; y < _o.height; y++) memcpy(luma + y * stride, luma, _o.width);
    if (!_noise) {
        NSMutableData *noise = [NSMutableData dataWithLength:1 << 20];
        arc4random_buf(noise.mutableBytes, noise.length);
        uint8_t *n = noise.mutableBytes;
        for (size_t i = 0; i < noise.length; i++) n[i] = 16 + n[i] % 220; // video range
        _noise = noise;
    }
    for (uint32_t y = _o.height * 3 / 4; y < _o.height; y++)
        memcpy(luma + y * stride,
               (const uint8_t *)_noise.bytes + arc4random_uniform((uint32_t)_noise.length - _o.width),
               _o.width);
    memset(CVPixelBufferGetBaseAddressOfPlane(b, 1), 128,
           CVPixelBufferGetBytesPerRowOfPlane(b, 1) * CVPixelBufferGetHeightOfPlane(b, 1));
    CVPixelBufferUnlockBaseAddress(b, 0);
    return b;
}

#pragma mark - Encode

- (BOOL)createEncoder {
    NSDictionary *spec = @{
        (__bridge NSString *)kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder : @YES
    };
    OSStatus err = VTCompressionSessionCreate(NULL, (int32_t)_o.width, (int32_t)_o.height,
                                              kCMVideoCodecType_HEVC, (__bridge CFDictionaryRef)spec,
                                              NULL, NULL, NULL, NULL, &_encoder);
    if (err) {
        [self fail:[NSString stringWithFormat:@"no hardware HEVC encoder for %ux%u (%d)", _o.width,
                                              _o.height, (int)err]];
        return NO;
    }
    NSDictionary *properties = @{
        (__bridge NSString *)kVTCompressionPropertyKey_RealTime : @YES,
        (__bridge NSString *)kVTCompressionPropertyKey_AllowFrameReordering : @NO,
        (__bridge NSString *)kVTCompressionPropertyKey_ProfileLevel :
            (__bridge NSString *)kVTProfileLevel_HEVC_Main_AutoLevel,
        (__bridge NSString *)kVTCompressionPropertyKey_AverageBitRate : @(_o.mbps * 1e6),
        (__bridge NSString *)kVTCompressionPropertyKey_ExpectedFrameRate : @(_o.fps),
        // TCP loses nothing, so keyframes are only a safety net.
        (__bridge NSString *)kVTCompressionPropertyKey_MaxKeyFrameInterval : @100000,
        (__bridge NSString *)kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration : @5,
        (__bridge NSString *)kVTCompressionPropertyKey_ColorPrimaries :
            (__bridge NSString *)kCVImageBufferColorPrimaries_ITU_R_709_2,
        (__bridge NSString *)kVTCompressionPropertyKey_TransferFunction :
            (__bridge NSString *)kCVImageBufferTransferFunction_sRGB,
        (__bridge NSString *)kVTCompressionPropertyKey_YCbCrMatrix :
            (__bridge NSString *)kCVImageBufferYCbCrMatrix_ITU_R_709_2,
    };
    for (NSString *key in properties) {
        err = VTSessionSetProperty(_encoder, (__bridge CFStringRef)key,
                                   (__bridge CFTypeRef)properties[key]);
        if (err) {
            [self fail:[NSString stringWithFormat:@"the encoder rejected %@ (%d)", key, (int)err]];
            return NO;
        }
    }
    return YES;
}

- (void)submit:(CVPixelBufferRef)image {
    if (_stopped) return;
    if (_dirty) _skipped++;
    CVPixelBufferRetain(image);
    CVPixelBufferRelease(_latest);
    _latest = image;
    _dirty = YES;
    [self encodeLatest];
}

- (void)encodeLatest {
    if (_stopped || !_latest || _inFlight >= MAX_IN_FLIGHT) return;
    // Evenly spaced whatever the real timing: it gives each frame the same size
    // budget. With real times, the encoder makes frames bigger as a slow link
    // lowers the frame rate, and latency climbs. Raw HEVC carries no timestamps.
    CMTime pts = CMTimeMakeWithSeconds(_frameIndex++ / _o.fps, 1000000);
    _repeats = _dirty ? 0 : _repeats + 1;
    _dirty = NO;
    _inFlight++;
    double start = _lastEncode = now();
    OSStatus err = VTCompressionSessionEncodeFrameWithOutputHandler(
        _encoder, _latest, pts, kCMTimeInvalid, NULL, NULL,
        ^(OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
            NSData *data = nil;
            if (status == noErr && sample && !(flags & kVTEncodeInfo_FrameDropped)) {
                data = annexB(sample);
                if (!data) status = kVTVideoEncoderMalfunctionErr;
            }
            [self send:data status:status start:start];
        });
    if (err) {
        _inFlight--;
        [self fail:[NSString stringWithFormat:@"encoding failed (%d)", (int)err]];
    }
}

// VideoToolbox outputs length-prefixed units with the parameter sets kept
// aside; a raw stream needs start codes and the parameter sets inline.
static NSData *annexB(CMSampleBufferRef sample) {
    CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sample);
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    size_t sets = 0;
    int prefix = 0;
    if (!format || !block ||
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, 0, NULL, NULL, &sets, &prefix) != noErr)
        return nil;

    size_t size = CMBlockBufferGetDataLength(block);
    NSMutableData *in = [NSMutableData dataWithLength:size];
    if (CMBlockBufferCopyDataBytes(block, 0, size, in.mutableBytes) != noErr) return nil;
    NSMutableData *out = [NSMutableData dataWithCapacity:size + 512];

    NSArray *attachments =
        (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    BOOL keyframe = ![[attachments.firstObject
        objectForKey:(__bridge NSString *)kCMSampleAttachmentKey_NotSync] boolValue];
    for (size_t i = 0; keyframe && i < sets; i++) {
        const uint8_t *set = NULL;
        size_t length = 0;
        if (CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, i, &set, &length, NULL, NULL) != noErr)
            return nil;
        [out appendBytes:START_CODE length:sizeof START_CODE];
        [out appendBytes:set length:length];
    }

    const uint8_t *p = in.bytes;
    for (size_t at = 0; at < size;) {
        if (size - at < (size_t)prefix) return nil;
        size_t length = 0;
        for (int i = 0; i < prefix; i++) length = length << 8 | p[at++];
        if (length > size - at) return nil;
        [out appendBytes:START_CODE length:sizeof START_CODE];
        [out appendBytes:p + at length:length];
        at += length;
    }
    [out appendBytes:DELIMITER length:sizeof DELIMITER];
    return out;
}

#pragma mark - Send

- (void)send:(NSData *)data status:(OSStatus)status start:(double)start {
    dispatch_async(_send, ^{
        int error = data ? netSend(self->_fd, data.bytes, data.length) : 0;
        double latency = now() - start;
        dispatch_async(self->_work, ^{
            self->_inFlight--;
            if (self->_stopped) return;
            if (status) {
                [self fail:[NSString stringWithFormat:@"encoding failed (%d)", (int)status]];
            } else if (error == EPIPE || error == ECONNRESET) {
                [self fail:@"the PC closed the connection"];
            } else if (error) {
                [self fail:[NSString stringWithFormat:@"connection lost: %s", strerror(error)]];
            } else {
                if (data) {
                    self->_sent++;
                    self->_bytes += data.length;
                    self->_latencySum += latency;
                    self->_latencyMax = MAX(self->_latencyMax, latency);
                }
                if (self->_dirty) [self encodeLatest];
            }
        });
    });
}

- (void)printStats {
    double elapsed = now() - _statsStart;
    if (elapsed < 2) return;
    printf("%.0f fps, %.1f Mb/s, encode+send %.1f ms (max %.1f), %u skipped\n", _sent / elapsed,
           _bytes * 8 / elapsed / 1e6, _sent ? _latencySum / _sent * 1000 : 0, _latencyMax * 1000,
           _skipped);
    _statsStart = now();
    _sent = _skipped = 0;
    _bytes = 0;
    _latencySum = _latencyMax = 0;
}

@end
