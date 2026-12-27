#if os(macOS) || (targetEnvironment(simulator) && DEBUG)
import Foundation
import CoreVideo

/// Keep only the latest unencoded picture. Never discard a compressed
/// dependent picture. The viewer must acknowledge each decoded picture.
public final class FrameSender {
    private let queue = DispatchQueue(label: "NearDesk.Video", qos: .default)
    private final class Worker {
        let format: VideoSize
        var encoder: ScreenEncoder?
        init(_ format: VideoSize) { self.format = format }
        func run(_ image: CVPixelBuffer, sequence: UInt32, complete: @escaping (VideoFrame?) -> Void) throws {
            if encoder == nil { encoder = try ScreenEncoder(format) }
            guard let encoder else { throw DeskError.codec }
            try encoder.submit(image, sequence: sequence, complete: complete)
        }
    }
    private let worker: Worker
    private var newest: CVPixelBuffer?
    private var encoding = false
    private var next: UInt32 = 0
    private var awaiting: [UInt32] = []
    private var stopped = false
    private var watchdog: DispatchWorkItem?
    private var encodeDeadline: DispatchWorkItem?
    private var drain: DispatchWorkItem?
    public var onFrame: (VideoFrame) -> Void = { _ in }
    public var onFailure: () -> Void = {}

    public init(_ format: VideoSize) throws {
        guard format.isValid else { throw DeskError.codec }
        worker = Worker(format)
    }

    public func offer(_ frame: CVPixelBuffer) {
        guard !stopped else { return }
        newest = frame
        pump()
    }

    public func acknowledge(_ sequence: UInt32) throws {
        guard !stopped, awaiting.first == sequence else { throw DeskError.protocolViolation }
        awaiting.removeFirst()
        arm()
        pump()
    }

    private func arm() {
        watchdog?.cancel()
        guard !awaiting.isEmpty else { watchdog = nil; return }
        let work = DispatchWorkItem { [weak self] in self?.onFailure() }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func pump() {
        guard !stopped, !encoding, awaiting.count < worker.format.maximumInFlight, let frame = newest else { return }
        newest = nil
        encoding = true
        let sequence = next
        next &+= 1
        let deadline = DispatchWorkItem { [weak self] in self?.onFailure() }
        encodeDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: deadline)
        let deliver: (VideoFrame?) -> Void = { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self, !stopped else { return }
                drain?.cancel()
                encodeDeadline?.cancel()
                encoding = false
                guard let result else { onFailure(); return }
                awaiting.append(sequence)
                if awaiting.count == 1 { arm() }
                onFrame(result)
                pump()
            }
        }
        let flush = DispatchWorkItem(qos: .utility, flags: .enforceQoS) { [weak worker] in
            worker?.encoder?.flush(through: sequence)
        }
        drain = flush
        queue.async { [worker] in
            do { try worker.run(frame, sequence: sequence, complete: deliver) }
            catch { deliver(nil) }
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(worker.format.framesPerSecond == 60 ? 17 : 35), execute: flush)
    }

    public func stop() {
        guard !stopped else { return }
        stopped = true
        drain?.cancel()
        queue.async(qos: .utility, flags: .enforceQoS) { [worker] in worker.encoder = nil }
        encodeDeadline?.cancel()
        newest = nil
        watchdog?.cancel()
        onFrame = { _ in }
        onFailure = {}
    }

    deinit { stop() }
}
#endif
