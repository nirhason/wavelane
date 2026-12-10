// SpikeLab — throwaway measurement harness for M0. Not shipped.
//
//   --scenario probe                         list Core Audio process objects
//   --scenario single   --pid P              one mutedWhenTapped tap, re-rendered
//   --scenario dual     --pid P              two taps on one process
//   --scenario liveedit --pid P --pid2 Q     add a process to a running tap
//   --scenario bundle   --bundle ID          tap addressed by bundle ID
//   --scenario devicetap                     tap the default output device's stream
//   --scenario devicestrip|globalstrip       mute-and-re-render everything on the output
//   --scenario driver                        exercise the installed spike HAL plug-in
//   --scenario glass                         Liquid Glass inside borderless panels
// Common: --seconds N  --gain G  --out /path/result.json
import AppKit
import CoreAudio

var options: [String: String] = [:]
var iterator = CommandLine.arguments.dropFirst().makeIterator()
while let argument = iterator.next() {
    if argument.hasPrefix("--"), let value = iterator.next() { options[String(argument.dropFirst(2))] = value }
}
let scenario = options["scenario"] ?? "probe"
let seconds = Double(options["seconds"] ?? "4") ?? 4
let gain = Float(options["gain"] ?? "0.5") ?? 0.5
let outPath = options["out"] ?? NSTemporaryDirectory() + "spikelab.json"

func finish(_ result: [String: Any]) -> Never {
    var result = result
    result["scenario"] = scenario
    let data = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    try? data.write(to: URL(fileURLWithPath: outPath))
    exit(0)
}

func pidOption(_ key: String) throws -> AudioObjectID {
    guard let text = options[key], let pid = pid_t(text) else {
        throw HALError(operation: "missing --\(key)", status: -1)
    }
    return try processObject(forPID: pid)
}

func runTapScenario() {
    do {
        let outputUID = try defaultOutputDeviceUID()
        switch scenario {
        case "probe":
            finish(["processes": try audioProcesses(), "defaultOutputUID": outputUID])

        case "single":
            let description = CATapDescription(stereoMixdownOfProcesses: [try pidOption("pid")])
            description.muteBehavior = .mutedWhenTapped
            let session = try TapSession(label: "single", description: description, outputUID: outputUID, renderGain: gain)
            try session.start()
            Thread.sleep(forTimeInterval: seconds)
            session.stop()
            finish(["sessions": [session.report()]])

        case "dual":
            let process = try pidOption("pid")
            let strip = CATapDescription(stereoMixdownOfProcesses: [process])
            strip.muteBehavior = .mutedWhenTapped
            let capture = CATapDescription(stereoMixdownOfProcesses: [process])
            capture.muteBehavior = .unmuted
            let a = try TapSession(label: "strip-mutedWhenTapped", description: strip, outputUID: outputUID, renderGain: gain)
            let b = try TapSession(label: "capture-unmuted", description: capture, outputUID: outputUID, renderGain: 0)
            try a.start()
            try b.start()
            Thread.sleep(forTimeInterval: seconds)
            a.stop(); b.stop()
            finish(["sessions": [a.report(), b.report()]])

        case "liveedit":
            let first = try pidOption("pid")
            let second = try pidOption("pid2")
            let description = CATapDescription(stereoMixdownOfProcesses: [first])
            description.muteBehavior = .mutedWhenTapped
            let session = try TapSession(label: "liveedit", description: description, outputUID: outputUID, renderGain: gain)
            try session.start()
            Thread.sleep(forTimeInterval: seconds / 2)
            let before = session.report()
            let status = session.setProcessesLive([first, second])
            Thread.sleep(forTimeInterval: seconds / 2)
            session.stop()
            finish(["beforeEdit": before, "afterEdit": session.report(), "setDescriptionStatus": Int(status)])

        case "bundle":
            guard let bundleID = options["bundle"] else { throw HALError(operation: "missing --bundle", status: -1) }
            let description = CATapDescription()
            description.bundleIDs = [bundleID]
            description.isMixdown = true
            description.isMono = false
            description.isExclusive = false
            description.muteBehavior = .unmuted
            let session = try TapSession(label: "bundle", description: description, outputUID: outputUID, renderGain: 0)
            try session.start()
            Thread.sleep(forTimeInterval: seconds)
            session.stop()
            finish(["sessions": [session.report()], "processes": try audioProcesses()])

        case "devicetap":
            // Taps the output device's own stream: what is actually sent to the hardware.
            let description = CATapDescription(excludingProcesses: [], deviceUID: outputUID, stream: 0)
            description.muteBehavior = .unmuted
            let session = try TapSession(label: "devicetap", description: description, outputUID: outputUID, renderGain: 0)
            try session.start()
            Thread.sleep(forTimeInterval: seconds)
            session.stop()
            finish(["sessions": [session.report()]])

        case "devicestrip", "globalstrip":
            // The M1 device-volume session: tap everything on the output except
            // ourselves, mute it at the tap, and re-render it with a gain.
            let own = try processObject(forPID: getpid())
            let description = scenario == "devicestrip"
                ? CATapDescription(excludingProcesses: [own], deviceUID: outputUID, stream: 0)
                : CATapDescription(stereoGlobalTapButExcludeProcesses: [own])
            description.muteBehavior = .mutedWhenTapped
            let session = try TapSession(label: scenario, description: description, outputUID: outputUID, renderGain: gain)
            try session.start()
            Thread.sleep(forTimeInterval: seconds)
            session.stop()
            finish(["sessions": [session.report()]])

        case "driver":
            finish(try runDriverScenario(seconds: seconds))

        default:
            finish(["error": "unknown scenario \(scenario)"])
        }
    } catch {
        finish(["error": String(describing: error)])
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if scenario == "glass" {
    MainActor.assumeIsolated { GlassScenario.run(seconds: seconds) }
} else {
    DispatchQueue.global(qos: .userInitiated).async { runTapScenario() }
    // Never hang: a pending permission prompt can block IO start indefinitely.
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 12) {
        finish(["error": "timeout — IO never completed (permission prompt pending or denied?)"])
    }
}
app.run()
