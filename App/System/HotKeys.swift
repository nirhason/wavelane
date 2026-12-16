import Carbon.HIToolbox
import Foundation

/// Shortcuts on ordinary keys that work whatever app is in front. The system
/// watches for exactly these and tells nothing of other keys, so it takes no
/// permission.
@MainActor
final class HotKeys {
    private static let signature: OSType = 0x5756_4C4E  // "WVLN"
    private static let repeatDelay: Duration = .milliseconds(400)
    private static let repeatInterval: Duration = .milliseconds(80)

    private let perform: (ShortcutAction) -> Void
    private var registered: [UInt32: (action: ShortcutAction, ref: EventHotKeyRef)] = [:]
    private var handler: EventHandlerRef?
    private var repeating: Task<Void, Never>?

    init(perform: @escaping (ShortcutAction) -> Void) {
        self.perform = perform
    }

    /// Replaces whatever was asked for before. Returns what was refused.
    func set(_ shortcuts: [ShortcutAction: KeyShortcut]) -> Set<ShortcutAction> {
        repeating?.cancel()
        registered.values.forEach { UnregisterEventHotKey($0.ref) }
        registered = [:]
        guard !shortcuts.isEmpty else { return [] }
        install()
        var refused: Set<ShortcutAction> = []
        for (index, action) in ShortcutAction.allCases.enumerated() {
            guard let shortcut = shortcuts[action], case let .code(code) = shortcut.key else { continue }
            var ref: EventHotKeyRef?
            let id = UInt32(index + 1)
            let status = RegisterEventHotKey(
                UInt32(code), shortcut.modifiers.carbon, EventHotKeyID(signature: Self.signature, id: id),
                GetEventDispatcherTarget(), 0, &ref
            )
            if status == noErr, let ref { registered[id] = (action, ref) } else { refused.insert(action) }
        }
        return refused
    }

    private func install() {
        guard handler == nil else { return }
        let kinds = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(
            GetEventDispatcherTarget(), hotKeyCallback, kinds.count, kinds,
            Unmanaged.passUnretained(self).toOpaque(), &handler
        )
    }

    fileprivate func received(id: UInt32, pressed: Bool) {
        repeating?.cancel()
        guard pressed, let action = registered[id]?.action else { return }
        perform(action)
        guard action.repeats else { return }
        repeating = Task { [weak self] in
            try? await Task.sleep(for: Self.repeatDelay)
            while !Task.isCancelled {
                self?.perform(action)
                try? await Task.sleep(for: Self.repeatInterval)
            }
        }
    }
}

/// C entry point; the system calls it on the main thread.
private func hotKeyCallback(
    call: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &id
    )
    guard status == noErr else { return status }
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    let number = id.id
    nonisolated(unsafe) let pointer = userData
    MainActor.assumeIsolated {
        Unmanaged<HotKeys>.fromOpaque(pointer).takeUnretainedValue().received(id: number, pressed: pressed)
    }
    return noErr
}
