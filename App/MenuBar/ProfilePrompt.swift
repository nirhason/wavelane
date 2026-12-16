import AppKit

enum ProfileNames {
    /// A name to offer for a new profile: the first "Profile N" not in use.
    static func suggestion(existing: [String]) -> String {
        var number = 1
        while existing.contains("Profile \(number)") { number += 1 }
        return "Profile \(number)"
    }
}

/// Asks for the name of a new profile. A menu cannot hold a text field, so
/// this is a small dialog of its own.
@MainActor
enum ProfilePrompt {
    /// The name the user typed, or nil if they changed their mind.
    static func askForName(existing: [String]) -> String? {
        let alert = NSAlert()
        alert.messageText = "Save Profile"
        alert.informativeText = "A profile remembers the volume, mute and output of every app, so you can come back to them later."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = ProfileNames.suggestion(existing: existing)
        field.placeholderString = "Name"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
