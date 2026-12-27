#if os(macOS) || (targetEnvironment(simulator) && DEBUG)
import Foundation
import VideoToolbox

final class Decoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    func decode(_ index: Int, _ sps: Data, _ pps: Data, _ bytes: Data,
                output: @escaping (CVPixelBuffer, CMTime) -> Void) throws {
        guard (0..<30).contains(index), !sps.isEmpty, !pps.isEmpty, !bytes.isEmpty else { throw Fault.video }
        if session == nil {
            let status = sps.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
                pps.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                    CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                        parameterSetPointers: [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!],
                        parameterSetSizes: [a.count, b.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
                }
            }
            guard status == 0, let format, format.dimensions.width == 640, format.dimensions.height == 360,
                  VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                    imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary,
                    outputCallback: nil, decompressionSessionOut: &session) == 0 else { throw Fault.video }
        }
        var block: CMBlockBuffer?
        var sample: CMSampleBuffer?
        let duration = CMTime(value: 1, timescale: 30)
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: CMTime(value: Int64(index), timescale: 30), decodeTimeStamp: .invalid)
        guard let session, CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
            blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes.count, flags: 0, blockBufferOut: &block) == 0, let block,
            bytes.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                offsetIntoDestination: 0, dataLength: bytes.count) }) == 0,
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 1, sampleSizeArray: [bytes.count], sampleBufferOut: &sample) == 0,
            let sample else { throw Fault.video }
        let result = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, image, pts, _ in
            if status == 0, let image { output(image, pts) }
        }
        guard result == 0 else { throw Fault.video }
    }
}
#endif
