import AppKit
import AudioEngine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let engine = Engine.live()
    private var model: MixerModel?
    private var statusItemController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = MixerModel(engine: engine)
        let controller = StatusItemController(model: model)
        self.model = model
        statusItemController = controller
        Task { [engine] in await engine.start() }

        // Development aid: open the panel at launch and print where it is.
        if CommandLine.arguments.contains("--show-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                controller.togglePanel()
                if let frame = controller.panelFrame {
                    let screenHeight = NSScreen.screens.first?.frame.height ?? 0
                    // x,y,w,h with a top-left origin, as `screencapture -R` wants it.
                    print("panel \(Int(frame.minX)),\(Int(screenHeight - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))")
                    fflush(stdout)
                }
            }
        }
    }
}
