import AppKit
import Carbon.HIToolbox

/// The keyboard's volume keys, which are not ordinary keys.
enum VolumeKey: String, Codable, CaseIterable {
    case up, down, mute

    var symbol: String {
        switch self {
        case .up: "speaker.wave.3.fill"
        case .down: "speaker.wave.1.fill"
        case .mute: "speaker.slash.fill"
        }
    }

    var name: String {
        switch self {
        case .up: "Volume Up"
        case .down: "Volume Down"
        case .mute: "Mute"
        }
    }
}

/// A key and what is held down with it.
struct KeyShortcut: Codable, Hashable {
    enum Key: Codable, Hashable {
        case volume(VolumeKey)
        /// Any other key, by its place on the keyboard: the same key whatever
        /// language is being typed.
        case code(UInt16)
    }

    struct Modifiers: OptionSet, Codable, Hashable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1)
        static let option = Modifiers(rawValue: 2)
        static let shift = Modifiers(rawValue: 4)
        static let command = Modifiers(rawValue: 8)

        init(rawValue: Int) { self.rawValue = rawValue }

        init(_ flags: NSEvent.ModifierFlags) {
            self = []
            if flags.contains(.control) { insert(.control) }
            if flags.contains(.option) { insert(.option) }
            if flags.contains(.shift) { insert(.shift) }
            if flags.contains(.command) { insert(.command) }
        }

        init(_ flags: CGEventFlags) {
            self = []
            if flags.contains(.maskControl) { insert(.control) }
            if flags.contains(.maskAlternate) { insert(.option) }
            if flags.contains(.maskShift) { insert(.shift) }
            if flags.contains(.maskCommand) { insert(.command) }
        }

        /// As macOS writes them, in its order.
        var symbols: String {
            (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "")
                + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
        }

        var names: [String] {
            [(Modifiers.control, "Control"), (.option, "Option"), (.shift, "Shift"), (.command, "Command")]
                .filter { contains($0.0) }.map(\.1)
        }

        var carbon: UInt32 {
            UInt32((contains(.control) ? controlKey : 0) | (contains(.option) ? optionKey : 0)
                | (contains(.shift) ? shiftKey : 0) | (contains(.command) ? cmdKey : 0))
        }
    }

    var key: Key
    var modifiers: Modifiers

    /// In words, for VoiceOver.
    var spoken: String {
        let last = switch key {
        case let .volume(key): key.name
        case let .code(code): KeyNames.name(of: code)
        }
        return (modifiers.names + [last]).joined(separator: " ")
    }
}

/// What is printed on a key.
enum KeyNames {
    private static let special: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ANSI_KeypadEnter: "⌅",
    ]
    private static let function: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
        kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    static func isFunctionKey(_ code: UInt16) -> Bool { function[Int(code)] != nil }

    static func name(of code: UInt16) -> String {
        special[Int(code)] ?? function[Int(code)] ?? letter(code) ?? "Key \(code)"
    }

    /// The Latin letter on the key, also while typing in another script.
    private static func letter(_ code: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(
                layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).uppercased()
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).isEmpty ? nil : text
    }
}
