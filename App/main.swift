import AppKit

// Menu-bar-only app (LSUIElement). AppKit owns the status item and panel;
// SwiftUI is hosted inside them.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
