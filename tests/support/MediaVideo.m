// Generate a silent four-second H.264 movie with alternating grey frames.
#import <AVFoundation/AVFoundation.h>

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithPath:@(argv[1])];
        AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeMPEG4 error:nil];
        NSDictionary *settings = @{AVVideoCodecKey: AVVideoCodecTypeH264,
                                   AVVideoWidthKey: @64, AVVideoHeightKey: @64};
        AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
                                                                     outputSettings:settings];
        AVAssetWriterInputPixelBufferAdaptor *frames = [AVAssetWriterInputPixelBufferAdaptor
            assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:nil];
        [writer addInput:input];
        if (![writer startWriting]) return 1;
        [writer startSessionAtSourceTime:kCMTimeZero];
        for (int i = 0; i < 8; i++) {
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
            while (!input.readyForMoreMediaData) {
                if (deadline.timeIntervalSinceNow <= 0) return 1;
                [NSThread sleepForTimeInterval:0.01];
            }
            CVPixelBufferRef frame;
            if (CVPixelBufferCreate(NULL, 64, 64, kCVPixelFormatType_32BGRA, NULL, &frame)) return 1;
            CVPixelBufferLockBaseAddress(frame, 0);
            memset(CVPixelBufferGetBaseAddress(frame), i % 2 ? 120 : 90, CVPixelBufferGetDataSize(frame));
            CVPixelBufferUnlockBaseAddress(frame, 0);
            BOOL ok = [frames appendPixelBuffer:frame withPresentationTime:CMTimeMake(i, 2)];
            CVPixelBufferRelease(frame);
            if (!ok) return 1;
        }
        [input markAsFinished];
        [writer endSessionAtSourceTime:CMTimeMake(4, 1)];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
        return writer.status == AVAssetWriterStatusCompleted ? 0 : 1;
    }
}
