import Foundation

/// The phone sends committed Unicode or an explicit editing key. The wire
/// format cannot encode arbitrary key codes, modifiers or held keys.
public enum KeyboardInput: Codable, Equatable {
    case text(String)
    case backspace
    case enter

    // Keep each commit within the Quartz Unicode event payload. Split at
    // extended grapheme boundaries, never inside a surrogate or joined emoji.
    public static let maxUnits = 20
    public static let maxCommitBytes = 2048
    public var isValid: Bool {
        switch self {
        case .backspace, .enter: return true
        case .text(let value):
            return !value.isEmpty && value.utf16.count <= Self.maxUnits
                && value.unicodeScalars.allSatisfy {
                    $0.properties.generalCategory != .control && $0.value != 0x2028 && $0.value != 0x2029
                }
        }
    }

    /// Reject a bad commit in full. Text pasted from a multiline field must
    /// never synthesize an implicit Return or a keyboard shortcut.
    public static func committed(_ text: String) -> [Self]? {
        guard !text.isEmpty, text.utf8.count <= maxCommitBytes else { return nil }
        var result: [Self] = []
        var part = ""
        for character in text {
            let units = String(character).utf16.count
            guard units <= maxUnits else { return nil }
            if part.utf16.count + units > maxUnits {
                result.append(.text(part))
                part = ""
            }
            part.append(character)
        }
        if !part.isEmpty { result.append(.text(part)) }
        return result.allSatisfy(\.isValid) ? result : nil
    }
}
