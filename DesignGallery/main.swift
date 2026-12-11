import AppKit

// The design round's gallery. A normal windowed app, separate from Wavelane
// itself: sample data only, no audio.

let app = NSApplication.shared
let delegate = GalleryAppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
