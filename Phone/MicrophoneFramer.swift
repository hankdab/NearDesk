import Foundation
#if !NEARDESK_OFFLINE_VOICE
import NearDeskKit
#endif

/// The input AudioQueue owns 640-byte buffers. Short callbacks can occur
/// during route changes or setup. Keep less than one frame between callbacks.
/// Lifetime is scoped to one queue, never the PhoneSession.
final class MicrophoneFramer {
    private var tail = Data()
    private var since: TimeInterval = 0

    func push(_ bytes: UnsafeRawPointer, count: Int, now: TimeInterval) -> Data? {
        guard count > 0, count <= VoicePCM.bytes, count.isMultiple(of: 2) else {
            tail = Data()
            return nil
        }
        if !tail.isEmpty && now - since > 0.1 { tail = Data() }
        if tail.isEmpty { since = now }
        tail.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
        guard tail.count >= VoicePCM.bytes else { return nil }
        let frame = Data(tail.prefix(VoicePCM.bytes))
        tail = Data(tail.dropFirst(VoicePCM.bytes))
        since = now
        return frame
    }
}
