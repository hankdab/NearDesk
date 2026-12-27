import Foundation
import VideoToolbox
let frames = Frames()
let samples = encode(frames)
let format = samples[0].formatDescription!
precondition(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264)
var decoder: VTDecompressionSession?
check(VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
    imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary,
    outputCallback: nil, decompressionSessionOut: &decoder))
let dec = decoder!
for sample in samples {
    check(VTDecompressionSessionDecodeFrame(dec, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
        status, _, image, pts, _ in
        check(status)
        frames.verify(image!, pts)
    })
}
check(VTDecompressionSessionFinishDelayedFrames(dec))
check(VTDecompressionSessionWaitForAsynchronousFrames(dec))
VTDecompressionSessionInvalidate(dec)
frames.finish()
print("PASS H.264 \(width)x\(height) \(count) frames, \(samples.reduce(0) { $0 + $1.totalSampleSize }) bytes, timestamps and stripe checked")
