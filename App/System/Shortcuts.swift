import AppKit
import Observation

/// What a shortcut can do.
enum ShortcutAction: String, CaseIterable, Codable {
    case nextTarget, previousTarget, volumeUpFine, volumeDownFine
    case appVolumeUp, appVolumeDown, appMute, togglePanel

    /// How the settings group them.
    static let volume: [ShortcutAction] = [.nextTarget, .previousTarget, .volumeUpFine, .volumeDownFine]
    static let playingApp: [ShortcutAction] = [.appVolumeUp, .appVolumeDown, .appMute]

    var title: String {
        switch self {
        case .nextTarget: "Next output or app"
        case .previousTarget: "Previous output or app"
        case .volumeUpFine: "Volume up, small step"
        case .volumeDownFine: "Volume down, small step"
        case .appVolumeUp: "Playing app: volume up"
        case .appVolumeDown: "Playing app: volume down"
        case .appMute: "Playing app: mute"
        case .togglePanel: "Open or close the panel"
        }
    }

    var standard: KeyShortcut {
        switch self {
        case .nextTarget: KeyShortcut(key: .volume(.up), modifiers: .option)
        case .previousTarget: KeyShortcut(key: .volume(.down), modifiers: .option)
        case .volumeUpFine: KeyShortcut(key: .volume(.up), modifiers: [.option, .shift])
        case .volumeDownFine: KeyShortcut(key: .volume(.down), modifiers: [.option, .shift])
        case .appVolumeUp: KeyShortcut(key: .volume(.up), modifiers: .control)
        case .appVolumeDown: KeyShortcut(key: .volume(.down), modifiers: .control)
        case .appMute: KeyShortcut(key: .volume(.mute), modifiers: .control)
        case .togglePanel: KeyShortcut(key: .volume(.mute), modifiers: .option)
        }
    }

    var mediaAction: MediaKeyAction {
        switch self {
        case .nextTarget: .nextTarget
        case .previousTarget: .previousTarget
        case .volumeUpFine: .volumeUp(fine: true)
        case .volumeDownFine: .volumeDown(fine: true)
        case .appVolumeUp: .playingApp(.up)
        case .appVolumeDown: .playingApp(.down)
        case .appMute: .playingApp(.mute)
        case .togglePanel: .togglePanel
        }
    }

    /// Goes on while the keys are held down.
    var repeats: Bool {
        switch self {
        case .volumeUpFine, .volumeDownFine, .appVolumeUp, .appVolumeDown: true
        case .nextTarget, .previousTarget, .appMute, .togglePanel: false
        }
    }
}

/// The user's shortcuts, kept in the app's preferences, and the recording of
/// a new one in the settings window.
@MainActor @Observable
final class Shortcuts {
    enum Problem: Equatable {
        case volumeKeyAlone, needsModifier, usedBy(ShortcutAction), taken

        var text: String {
            switch self {
            case .volumeKeyAlone: "The volume keys alone always change the volume. Hold ⌃, ⌥, ⇧ or ⌘ as well."
            case .needsModifier: "Hold ⌃ or ⌥ as well, or ⌘ together with another of them."
            case let .usedBy(action): "Already used for “\(action.title)”."
            case .taken: "Another app or macOS uses that one."
            }
        }
    }

    /// Only what differs from the standard; a nil inside is "none".
    private struct Change: Codable, Equatable { var shortcut: KeyShortcut? }
    private var changes: [String: Change]

    private(set) var recording: ShortcutAction?
    private(set) var problem: (action: ShortcutAction, what: Problem)?

    /// Asks the system for the shortcuts on ordinary keys, and says which it
    /// refused. The volume keys come through `MediaKeyTap`.
    @ObservationIgnored var onChange: (([ShortcutAction: KeyShortcut]) -> Set<ShortcutAction>)?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var keyMonitor: Any?
    private static let key = "shortcuts"

    /// Without preferences they last as long as this object.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        changes = defaults?.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([String: Change].self, from: $0) } ?? [:]
    }

    subscript(action: ShortcutAction) -> KeyShortcut? {
        if let change = changes[action.rawValue] { return change.shortcut }
        return action.standard
    }

    var isStandard: Bool { changes.isEmpty }

    /// What a volume key does with these held down: a shortcut, or else what
    /// the key always does.
    func action(for key: VolumeKey, _ modifiers: KeyShortcut.Modifiers) -> MediaKeyAction {
        let pressed = KeyShortcut(key: .volume(key), modifiers: modifiers)
        if let action = ShortcutAction.allCases.first(where: { self[$0] == pressed }) { return action.mediaAction }
        return switch key {
        case .up: .volumeUp(fine: false)
        case .down: .volumeDown(fine: false)
        case .mute: .mute
        }
    }

    // MARK: Changing

    func set(_ shortcut: KeyShortcut?, for action: ShortcutAction) -> Problem? {
        if let shortcut, let problem = check(shortcut, for: action) { return problem }
        let before = changes
        changes[action.rawValue] = shortcut == action.standard ? nil : Change(shortcut: shortcut)
        if apply().contains(action) {
            changes = before
            _ = apply()
            return .taken
        }
        store()
        return nil
    }

    private func check(_ shortcut: KeyShortcut, for action: ShortcutAction) -> Problem? {
        switch shortcut.key {
        case .volume:
            if shortcut.modifiers.isEmpty { return .volumeKeyAlone }
        case let .code(code):
            // Taken from every app, so never a key that types something, nor
            // one of the plain ⌘ shortcuts that all apps share.
            let others = shortcut.modifiers.subtracting(.shift)
            let isPlainCommand = shortcut.modifiers == .command
            if !KeyNames.isFunctionKey(code), others.isEmpty || isPlainCommand { return .needsModifier }
        }
        return ShortcutAction.allCases.first { $0 != action && self[$0] == shortcut }.map(Problem.usedBy)
    }

    /// Back to the standard one; if another action has it now, it says so.
    func restoreStandard(_ action: ShortcutAction) {
        problem = set(action.standard, for: action).map { (action, $0) }
    }

    func restoreStandard() {
        cancelRecording()
        problem = nil
        changes = [:]
        _ = apply()
        store()
    }

    /// Hands the shortcuts on ordinary keys to the system.
    @discardableResult
    func apply() -> Set<ShortcutAction> {
        var keys: [ShortcutAction: KeyShortcut] = [:]
        for action in ShortcutAction.allCases {
            if let shortcut = self[action], case .code = shortcut.key { keys[action] = shortcut }
        }
        return onChange?(keys) ?? []
    }

    private func store() {
        if let data = try? JSONEncoder().encode(changes) { defaults?.set(data, forKey: Self.key) }
    }

    // MARK: Recording

    /// The next keys pressed become this shortcut.
    func record(_ action: ShortcutAction) {
        cancelRecording()
        problem = nil
        recording = action
        // So that the shortcuts there are now can be pressed and not acted on.
        _ = onChange?([:])
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode, modifiers = KeyShortcut.Modifiers(event.modifierFlags)
            MainActor.assumeIsolated { self?.keyPressed(code, modifiers) }
            return nil
        }
    }

    func keyPressed(_ code: UInt16, _ modifiers: KeyShortcut.Modifiers) {
        guard let action = recording else { return }
        if modifiers.isEmpty, code == 53 {                       // Esc
            cancelRecording()
        } else if modifiers.isEmpty, code == 51 || code == 117 { // Delete
            cancelRecording()
            _ = set(nil, for: action)
        } else {
            offer(KeyShortcut(key: .code(code), modifiers: modifiers))
        }
    }

    /// True when the press was for the recording.
    func volumeKeyPressed(_ key: VolumeKey, _ modifiers: KeyShortcut.Modifiers) -> Bool {
        guard recording != nil else { return false }
        offer(KeyShortcut(key: .volume(key), modifiers: modifiers))
        return true
    }

    /// Goes on recording after one that cannot be used.
    private func offer(_ shortcut: KeyShortcut) {
        guard let action = recording else { return }
        if let found = set(shortcut, for: action) {
            problem = (action, found)
            _ = onChange?([:])
        } else {
            cancelRecording()
        }
    }

    func cancelRecording() {
        guard recording != nil else { return }
        recording = nil
        problem = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        _ = apply()
    }
}
