import AppKit
import AudioEngine

// Menu-bar-only app (LSUIElement). AppKit owns the status item and panel;
// SwiftUI is hosted inside them.

#if DEBUG
/// Development builds only.
/// `--closed-loop-check <tone-pid> <out.json>`: run the audio self-test
/// without any UI, write the result as JSON, and exit.
func runClosedLoopCheckIfAsked() {
    let arguments = CommandLine.arguments
    guard let flag = arguments.firstIndex(of: "--closed-loop-check"), arguments.count > flag + 2,
          let pid = pid_t(arguments[flag + 1]) else { return }
    let output = URL(fileURLWithPath: arguments[flag + 2])
    Task.detached {
        var payload: Data
        do {
            payload = try JSONEncoder().encode(try await ClosedLoopCheck.run(tonePID: pid, seconds: 3))
        } catch {
            payload = (try? JSONEncoder().encode(["error": "\(error)"])) ?? Data()
        }
        try? payload.write(to: output, options: .atomic)
        exit(0)
    }
    dispatchMain()
}

/// `--permission-probe <out.json>`: run the audio-permission probe without any
/// UI, write what it measured as JSON, and exit.
func runPermissionProbeIfAsked() {
    let arguments = CommandLine.arguments
    guard let flag = arguments.firstIndex(of: "--permission-probe"), arguments.count > flag + 1 else { return }
    let output = URL(fileURLWithPath: arguments[flag + 1])
    Task.detached {
        let payload = (try? JSONEncoder().encode(await CapturePermissionProbe.report())) ?? Data()
        try? payload.write(to: output, options: .atomic)
        exit(0)
    }
    dispatchMain()
}

runClosedLoopCheckIfAsked()
runPermissionProbeIfAsked()
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
