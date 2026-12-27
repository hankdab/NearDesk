import Foundation
import VideoToolbox

let width = 640, height = 360, count = 30
func check(_ status: OSStatus) { precondition(status == noErr, "OSStatus \(status)") }

// Move a bright vertical strip through a dark grayscale frame.
func source(_ index: Int) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    check(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                              [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer))
    let image = buffer!
    check(CVPixelBufferLockBaseAddress(image, []))
    defer { check(CVPixelBufferUnlockBaseAddress(image, [])) }
    let base = CVPixelBufferGetBaseAddress(image)!
    for y in 0..<height {
        let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt32.self)
        for x in 0..<width {
            row[x] = (index*20..<index*20+60).contains(x) ? 0xffeeeeee : 0xff181818
        }
    }
    return image
}

final class Frames: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = [CMSampleBuffer]()
    private var verified = Set<Int>()
    func append(_ sample: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        samples.append(sample)
    }
    func snapshot() -> [CMSampleBuffer] {
        lock.lock(); defer { lock.unlock() }
        return samples
    }
    func verify(_ image: CVPixelBuffer, _ pts: CMTime) {
        let index = Int(CMTimeConvertScale(pts, timescale: 30, method: .default).value)
        precondition((0..<count).contains(index))
        precondition(CVPixelBufferGetWidth(image) == width && CVPixelBufferGetHeight(image) == height)
        precondition(CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA)
        check(CVPixelBufferLockBaseAddress(image, .readOnly))
        defer { check(CVPixelBufferUnlockBaseAddress(image, .readOnly)) }
        let row = CVPixelBufferGetBaseAddress(image)!.advanced(by: 180 * CVPixelBufferGetBytesPerRow(image))
        for x in stride(from: 10, to: width, by: 20) {
            let expected = (index*20..<index*20+60).contains(x) ? 238 : 24
            precondition(abs(Int(row.load(fromByteOffset: x*4, as: UInt8.self)) - expected) < 35)
        }
        lock.lock(); defer { lock.unlock() }
        precondition(verified.insert(index).inserted)
    }
    func finish() {
        lock.lock(); defer { lock.unlock() }
        precondition(verified.count == count)
    }
}

func encode(_ frames: Frames) -> [CMSampleBuffer] {
    var encoder: VTCompressionSession?
    check(VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
        codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
        compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &encoder))
    let enc = encoder!
    check(VTSessionSetProperty(enc, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue))
    check(VTSessionSetProperty(enc, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse))
    for i in 0..<count {
        check(VTCompressionSessionEncodeFrame(enc, imageBuffer: source(i),
            presentationTimeStamp: CMTime(value: Int64(i), timescale: 30),
            duration: CMTime(value: 1, timescale: 30), frameProperties: [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary, infoFlagsOut: nil) {
                status, flags, sample in
                check(status)
                precondition(!flags.contains(.frameDropped))
                frames.append(sample!)
            })
    }
    check(VTCompressionSessionCompleteFrames(enc, untilPresentationTimeStamp: .invalid))
    VTCompressionSessionInvalidate(enc)
    let samples = frames.snapshot()
    precondition(samples.count == count)
    return samples
}

#if LAB
func packets() -> [Message] {
    encode(Frames()).enumerated().map { index, sample in
        func parameter(_ i: Int) -> Data {
            var ptr: UnsafePointer<UInt8>?
            var n = 0
            check(CMVideoFormatDescriptionGetH264ParameterSetAtIndex(sample.formatDescription!,
                parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &n,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil))
            return Data(bytes: ptr!, count: n)
        }
        let block = sample.dataBuffer!
        var bytes = Data(count: block.dataLength)
        check(bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0,
            dataLength: $0.count, destination: $0.baseAddress!) })
        return .video(index, parameter(0), parameter(1), bytes)
    }
}
#endif
