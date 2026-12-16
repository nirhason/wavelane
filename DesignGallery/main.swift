import AppKit

// The design round's gallery. A normal windowed app, separate from Wavelane
// itself: sample data only, no audio.

let app = NSApplication.shared
let delegate = GalleryAppDelegate()
if let flag = CommandLine.arguments.firstIndex(of: "--render"), flag + 1 < CommandLine.arguments.count {
    // Pictures only: no window, no Dock icon.
    app.setActivationPolicy(.prohibited)
    GalleryRenderer.run(folder: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
} else {
    app.delegate = delegate
    app.setActivationPolicy(.regular)
}
app.run()
