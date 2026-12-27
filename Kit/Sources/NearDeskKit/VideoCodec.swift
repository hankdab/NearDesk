import Foundation
import VideoToolbox

/// A synchronous adapter used on a private serial worker. VideoToolbox may
/// invoke its output handler on another queue before completion returns.
private final class Output<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?
    func set(_ value: Value) { lock.lock(); stored = value; lock.unlock() }
    func get() throws -> Value {
        lock.lock()
        defer { lock.unlock() }
        guard let stored else { throw DeskError.codec }
        return stored
    }
}

#if os(macOS) || (targetEnvironment(simulator) && DEBUG)
public final class ScreenEncoder {
    private let session: VTCompressionSession
    private let size: VideoSize

    public init(_ size: VideoSize) throws {
        var created: VTCompressionSession?
        guard size.isValid, VTCompressionSessionCreate(allocator: nil, width: Int32(size.width), height: Int32(size.height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
            compressionSessionOut: &created) == noErr, let created else { throw DeskError.codec }
        session = created
        self.size = size
        let smooth = size.framesPerSecond == 60
        let bitrate = max(1_500_000, min(smooth ? 14_000_000 : 9_000_000,
                                         size.width * size.height * (smooth ? 6 : 4)))
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Main_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: size.framesPerSecond,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: size.framesPerSecond * 2
        ]
        // Request a minimal compression window when supported by the selected encoder.
        _ = VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        guard VTSessionSetProperties(created, propertyDictionary: settings as CFDictionary) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(created) == noErr else { throw DeskError.codec }
    }

    /// Do not flush the compressor after every frame. A real-time, non-
    /// reordering session delivers the output asynchronously.
    public func submit(_ image: CVPixelBuffer, sequence: UInt32,
                       complete: @escaping (VideoFrame?) -> Void) throws {
        guard CVPixelBufferGetWidth(image) == size.width, CVPixelBufferGetHeight(image) == size.height else {
            throw DeskError.codec
        }
        let result = VTCompressionSessionEncodeFrame(session, imageBuffer: image,
            presentationTimeStamp: CMTime(value: Int64(sequence), timescale: size.timescale),
            duration: CMTime(value: 1, timescale: size.timescale), frameProperties: nil, infoFlagsOut: nil) { status, flags, sample in
                guard status == noErr, !flags.contains(.frameDropped), let sample else { complete(nil); return }
                complete(try? ScreenEncoder.packet(sample, sequence: sequence))
            }
        guard result == noErr else { throw DeskError.codec }
    }

    /// A software encoder can buffer the only picture of an idle desktop.
    /// Drain only after a frame missed its normal deadline, never on the UI thread.
    func flush(through sequence: UInt32) {
        _ = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp:
            CMTime(value: Int64(sequence), timescale: size.timescale))
    }

    private static func packet(_ sample: CMSampleBuffer, sequence: UInt32) throws -> VideoFrame {
        guard let format = sample.formatDescription, let block = sample.dataBuffer,
              (1..<Packet.limit).contains(block.dataLength) else { throw DeskError.codec }
        func parameter(_ index: Int) throws -> Data {
            var pointer: UnsafePointer<UInt8>?
            var length = 0
            var header: Int32 = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format,
                parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &length,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: &header) == noErr,
                let pointer, header == 4, (1...4096).contains(length) else { throw DeskError.codec }
            return Data(bytes: pointer, count: length)
        }
        var bytes = Data(count: block.dataLength)
        guard bytes.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0,
            dataLength: $0.count, destination: $0.baseAddress!) }) == noErr else { throw DeskError.codec }
        return try VideoFrame(sequence: sequence, sps: parameter(0), pps: parameter(1), bytes: bytes)
    }

    deinit { VTCompressionSessionInvalidate(session) }
}
#endif

public final class ScreenDecoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameters: (Data, Data)?
    private let size: VideoSize
    private var next: UInt32 = 0

    public init(_ size: VideoSize) throws {
        guard size.isValid else { throw DeskError.codec }
        self.size = size
    }

    private func prepare(_ sps: Data, _ pps: Data) throws {
        guard (1...4096).contains(sps.count), (1...4096).contains(pps.count) else { throw DeskError.codec }
        let status = sps.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
            pps.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                    parameterSetPointers: [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!],
                    parameterSetSizes: [a.count, b.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard status == noErr, let format, format.dimensions.width == size.width, format.dimensions.height == size.height,
              VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                                        kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                outputCallback: nil, decompressionSessionOut: &session) == noErr else { throw DeskError.codec }
        parameters = (sps, pps)
    }

    public func decode(_ frame: VideoFrame) throws -> CVPixelBuffer {
        let bytes = frame.bytes
        guard next == frame.sequence, (1...Packet.limit).contains(bytes.count) else { throw DeskError.protocolViolation }
        if session == nil { try prepare(frame.sps, frame.pps) }
        guard parameters?.0 == frame.sps, parameters?.1 == frame.pps, let session, let format else { throw DeskError.codec }
        var block: CMBlockBuffer?
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: size.timescale),
            presentationTimeStamp: CMTime(value: Int64(next), timescale: size.timescale), decodeTimeStamp: .invalid)
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
            blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes.count, flags: 0, blockBufferOut: &block) == noErr, let block,
            bytes.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                offsetIntoDestination: 0, dataLength: bytes.count) }) == noErr,
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 1, sampleSizeArray: [bytes.count], sampleBufferOut: &sample) == noErr,
            let sample else { throw DeskError.codec }
        let output = Output<CVPixelBuffer>()
        let result = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, image, _, _ in
            if status == noErr, let image { output.set(image) }
        }
        // No asynchronous or temporal-processing flags are enabled. The output
        // handler has completed when DecodeFrame returns (VTDecompressionSession.h).
        guard result == noErr else {
            throw DeskError.codec
        }
        let image = try output.get()
        guard CVPixelBufferGetWidth(image) == size.width, CVPixelBufferGetHeight(image) == size.height else {
            throw DeskError.codec
        }
        next &+= 1
        return image
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }
}
