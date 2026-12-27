import AppKit
import CoreGraphics
import Foundation
import NearDeskKit

struct ClickSequence {
    private var previous: (point: CGPoint, time: TimeInterval)?
    private var held: CGPoint?
    private var count: Int64 = 1
    private var dragged = false

    mutating func update(_ input: LocalPointer, now: TimeInterval, interval: TimeInterval) -> Int64 {
        switch input {
        case .down(let point):
            if let previous, now >= previous.time, now - previous.time <= interval,
               hypot(point.x - previous.point.x, point.y - previous.point.y) <= 4 {
                count = min(3, count + 1)
            } else { count = 1 }
            previous = nil
            dragged = false
            held = point
        case .drag:
            dragged = true
            previous = nil
        case .up:
            if let held, !dragged { previous = (held, now) }
            held = nil
        case .rightClick, .keyboard:
            self = ClickSequence()
        case .wheel, .hover:
            previous = nil
        }
        return count
    }
}

/// Pointer coordinates stay within the selected display. Text follows
/// macOS keyboard focus. There is no clipboard or shortcut channel.
final class LocalMouse {
    private var clicks = ClickSequence()
    func resetClicks() { clicks = ClickSequence() }

    let displayID: CGDirectDisplayID
    let bounds: CGRect
    var valid: Bool {
        CGDisplayIsActive(displayID) != 0 && CGDisplayBounds(displayID) == bounds && CGPreflightPostEventAccess()
    }

    init(displayID: CGDirectDisplayID, bounds: CGRect) {
        self.displayID = displayID
        self.bounds = bounds
    }

    /// Prepare both events before sending either. Right-click is one
    /// authenticated action, so a disconnect cannot strand the button down.
    static func rightClickEvents(at point: CGPoint, in display: CGRect) -> [CGEvent]? {
        guard display.contains(point),
              let down = CGEvent(mouseEventSource: nil, mouseType: .rightMouseDown,
                                 mouseCursorPosition: point, mouseButton: .right),
              let up = CGEvent(mouseEventSource: nil, mouseType: .rightMouseUp,
                               mouseCursorPosition: point, mouseButton: .right) else { return nil }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        return [down, up]
    }

    func post(_ input: LocalPointer) -> Bool {
        let clickCount = clicks.update(input, now: ProcessInfo.processInfo.systemUptime, interval: NSEvent.doubleClickInterval)
        let point: CGPoint
        let kind: CGEventType
        switch input {
        case .hover(let p): point = p; kind = .mouseMoved
        case .down(let p): point = p; kind = .leftMouseDown
        case .drag(let p): point = p; kind = .leftMouseDragged
        case .up(let p): point = p; kind = .leftMouseUp
        case .keyboard(let input):
            guard valid, HostModel.interactiveConsole(),
                  let pair = LocalKeyboard.events(for: input) else { return false }
            for event in pair { event.post(tap: .cghidEventTap) }
            return true
        case .rightClick(let p):
            guard valid, let pair = Self.rightClickEvents(at: p, in: bounds) else { return false }
            for event in pair { event.post(tap: .cghidEventTap) }
            return true
        case let .wheel(dy, p):
            guard valid, bounds.contains(p), (-360...360).contains(dy),
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                    wheel1: Int32(-dy), wheel2: 0, wheel3: 0) else { return false }
            event.location = p
            event.flags = []
            event.post(tap: .cghidEventTap)
            return true
        }
        // A cleanup release may still be required during display removal.
        guard bounds.contains(point), (kind == .leftMouseUp || valid),
              let event = CGEvent(mouseEventSource: nil, mouseType: kind,
                mouseCursorPosition: point, mouseButton: .left) else { return false }
        event.flags = []
        if kind == .leftMouseDown || kind == .leftMouseUp { event.setIntegerValueField(.mouseEventClickState, value: clickCount) }
        event.post(tap: .cghidEventTap)
        return true
    }
}
