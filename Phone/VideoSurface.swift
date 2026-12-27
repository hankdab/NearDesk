import SwiftUI
import AVFoundation

/// Present decoded IOSurfaces directly via the system compositor. Each Duo
/// lens has its own renderer without a second decode or a CPU image copy.
struct VideoSurface: UIViewRepresentable {
    let buffer: CVPixelBuffer

    func makeUIView(context: Context) -> PictureView { PictureView() }
    func updateUIView(_ view: PictureView, context: Context) { view.show(buffer) }

    final class PictureView: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
        private var previous: CVPixelBuffer?

        func show(_ buffer: CVPixelBuffer) {
            guard previous !== buffer, let layer = layer as? AVSampleBufferDisplayLayer else { return }
            let renderer = layer.sampleBufferRenderer
            if renderer.status == .failed || !renderer.isReadyForMoreMediaData { renderer.flush() }
            var format: CMVideoFormatDescription?
            var sample: CMSampleBuffer?
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer,
                formatDescriptionOut: &format) == noErr, let format,
                CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer,
                    formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
                let sample else { return }
            guard let entries = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
                  let attributes = (entries as NSArray).firstObject as? NSMutableDictionary else { return }
            attributes[kCMSampleAttachmentKey_DisplayImmediately] = true
            layer.videoGravity = .resizeAspect
            renderer.enqueue(sample)
            previous = buffer
        }
    }
}
