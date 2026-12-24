import AppKit
import SwiftUI

// The design round's gallery. A normal windowed app, separate from Wavelane
// itself: sample data only, no audio.

let app = NSApplication.shared
let delegate = GalleryAppDelegate()
// `--render-icon <file>`: the app's icon as a 1024-pixel picture, on the grid
// macOS icons are drawn on: the tile fills 824 of the 1024, with a soft shadow.
if let flag = CommandLine.arguments.firstIndex(of: "--render-icon"), flag + 1 < CommandLine.arguments.count {
    let icon = ClearIcon(size: 824)
        .shadow(color: .black.opacity(0.3), radius: 10, y: 10)
        .frame(width: 1024, height: 1024)
    let renderer = ImageRenderer(content: icon)
    renderer.scale = 1
    guard let image = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { exit(1) }
    try png.write(to: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
    exit(0)
}

if let flag = CommandLine.arguments.firstIndex(of: "--render"), flag + 1 < CommandLine.arguments.count {
    // Pictures only: no window, no Dock icon.
    app.setActivationPolicy(.prohibited)
    GalleryRenderer.run(folder: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
} else {
    app.delegate = delegate
    app.setActivationPolicy(.regular)
}
app.run()
