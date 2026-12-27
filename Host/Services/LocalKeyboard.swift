import CoreGraphics
import NearDeskKit

/// Build the complete pair before posting anything. Never modify the Mac
/// pasteboard or switch its input source. No key is held across packets.
enum LocalKeyboard {
    static func events(for input: KeyboardInput) -> [CGEvent]? {
        guard input.isValid else { return nil }
        let code: CGKeyCode
        switch input {
        case .text: code = 0
        case .backspace: code = 0x33
        case .enter: code = 0x24
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return nil }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            if case .text(let value) = input {
                let units = Array(value.utf16)
                units.withUnsafeBufferPointer { buffer in
                    event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!)
                }
            }
        }
        return [down, up]
    }
}
