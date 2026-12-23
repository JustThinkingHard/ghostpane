// Decodes a raw HEVC file. Prints "<width>x<height> frames=<n> bad=<n> delimiters=<n>".
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>

int main(int argc, char **argv) {
    NSData *file = [NSData dataWithContentsOfFile:@(argv[1])];
    const uint8_t *p = file.bytes;
    NSMutableArray<NSData *> *units = [NSMutableArray array];
    size_t start = 0;
    BOOL inside = NO;
    for (size_t i = 0; i + 4 <= file.length; i++) {
        if (p[i] || p[i + 1] || p[i + 2] || p[i + 3] != 1) continue;
        if (inside) [units addObject:[file subdataWithRange:NSMakeRange(start, i - start)]];
        start = i + 4;
        inside = YES;
        i += 3;
    }
    if (inside) [units addObject:[file subdataWithRange:NSMakeRange(start, file.length - start)]];

    __block int good = 0, bad = 0;
    int delimiters = 0, index = 0;
    NSData *sets[3] = {0};
    CMFormatDescriptionRef format = NULL;
    VTDecompressionSessionRef decoder = NULL;
    for (NSData *unit in units) {
        int type = ((const uint8_t *)unit.bytes)[0] >> 1 & 63;
        if (type == 35) delimiters++;
        if (type >= 32 && type <= 34) sets[type - 32] = unit;
        if (type > 31) continue;
        if (!format) {
            if (!sets[0] || !sets[1] || !sets[2]) { bad++; continue; }
            const uint8_t *q[] = {sets[0].bytes, sets[1].bytes, sets[2].bytes};
            size_t n[] = {sets[0].length, sets[1].length, sets[2].length};
            if (CMVideoFormatDescriptionCreateFromHEVCParameterSets(NULL, 3, q, n, 4, NULL, &format)) return 1;
            if (VTDecompressionSessionCreate(NULL, format, NULL, NULL, NULL, &decoder)) return 1;
        }
        uint32_t length = CFSwapInt32HostToBig((uint32_t)unit.length);
        size_t size = unit.length + 4;
        CMBlockBufferRef block;
        CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, kCMBlockBufferAssureMemoryNowFlag, &block);
        CMBlockBufferReplaceDataBytes(&length, block, 0, 4);
        CMBlockBufferReplaceDataBytes(unit.bytes, block, 4, unit.length);
        CMSampleTimingInfo timing = {kCMTimeInvalid, CMTimeMake(index++, 60), kCMTimeInvalid};
        CMSampleBufferRef sample;
        CMSampleBufferCreateReady(NULL, block, format, 1, 1, &timing, 1, &size, &sample);
        VTDecompressionSessionDecodeFrameWithOutputHandler(decoder, sample, 0, NULL,
            ^(OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime a, CMTime b) {
                if (status || !image) bad++; else good++;
            });
        CFRelease(sample);
        CFRelease(block);
    }
    CMVideoDimensions d = format ? CMVideoFormatDescriptionGetDimensions(format) : (CMVideoDimensions){0, 0};
    printf("%dx%d frames=%d bad=%d delimiters=%d\n", d.width, d.height, good, bad, delimiters);
}
