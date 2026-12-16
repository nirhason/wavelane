import AppKit
import Observation

/// Whether the panel is being worked with from the keyboard. The ring that
/// shows which control the arrow keys move is drawn only then: after a click
/// it would say nothing the pointer does not.
@MainActor @Observable
final class KeyboardUse {
    static let shared = KeyboardUse()

    private(set) var isActive = false

    func noticed(_ type: NSEvent.EventType) {
        let new: Bool
        switch type {
        case .keyDown: new = true
        case .leftMouseDown, .rightMouseDown: new = false
        default: return
        }
        if new != isActive { isActive = new }
    }
}
