#if DEBUG
import AppKit
import AudioEngine
import SwiftUI

/// Development aid: lets a script stand in for the mouse on the running
/// app, so that it can be checked with nobody at the Mac.
///
/// It listens for the distributed notification `dev.wavelane.debug`, whose
/// object is one line of text:
///
///     panel                       open or close the panel
///     volume <app id> <0…4>       what dragging an app's slider sends
///     mute <app id> <0|1>
///     exclude <app id> <0|1>
///     pin <app id> <0|1>
///     hide <app id> <0|1>
///     leave-safe-mode
///     eq <app id> [ten gains in dB, comma separated]   none turns it off, "reset" forgets them
///     balance <app id> <-1...1>
///     output-eq [ten gains in dB]         the same for the output in use; none turns it off, "reset" forgets them
///     output-balance <-1...1>
///     default-output <device uid>         what choosing a device in the Output row sends
///     output <app id> [device uid]        send an app to an output, or back
///     save-profile <name> / apply-profile <name> / delete-profile <name>
///     prefer <uid>|<uid>|…        the order of preferred outputs
///     also-outputs [uid|uid…]     the outputs that play along; none stops them
///     app-also <app id> [uid|uid…]        the outputs one app plays along on
///     output-volume <uid> <0…1>   an output's own level
///     sample-rate <uid> <rate>
///     virtual <JSON of a VirtualDevice>   add or change one, as the routing window does
///     virtual-remove <id>
///     microphone                  ask for the microphone permission
///     routing                     open the routing window
///     render <folder>             draw the panel as it is now, and write
///                                 the rows and meters beside it as text
///
/// Commands go through `MixerModel.send`, the same door the views use.
/// Only debug builds have this.
@MainActor
final class DebugRemote {
    static let name = Notification.Name("dev.wavelane.debug")

    private let model: MixerModel
    private let controller: StatusItemController
    private var observer: NSObjectProtocol?
    private var windows: [NSWindow] = []

    init(model: MixerModel, controller: StatusItemController) {
        self.model = model
        self.controller = controller
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.name, object: nil, queue: .main
        ) { [weak self] notification in
            guard let line = notification.object as? String else { return }
            MainActor.assumeIsolated { self?.run(line) }
        }
    }

    private func run(_ line: String) {
        let words = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard let verb = words.first else { return }
        let id = words.count > 1 ? words[1] : ""
        let value = words.count > 2 ? words[2] : ""
        let on = value == "1"
        switch verb {
        case "panel": controller.togglePanel()
        case "volume": if let level = Float(value) { model.send(.setAppVolume(id, level)) }
        case "mute": model.send(.setAppMuted(id, on))
        case "exclude": model.send(.setAppExcluded(id, on))
        case "pin": model.send(.setAppPinned(id, on))
        case "hide": model.send(.setAppHidden(id, on))
        case "leave-safe-mode": model.send(.leaveSafeMode)
        case "output": model.send(.setAppOutput(id, value.isEmpty ? nil : value))
        case "save-profile": model.send(.saveProfile(String(line.dropFirst("save-profile ".count))))
        case "apply-profile": model.send(.applyProfile(String(line.dropFirst("apply-profile ".count))))
        case "delete-profile": model.send(.deleteProfile(String(line.dropFirst("delete-profile ".count))))
        case "prefer": model.send(.setOutputPriority(line.dropFirst("prefer".count).split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }))
        case "default-output":
            model.send(.selectDevice(String(line.dropFirst("default-output ".count)), role: .output))
        case "output-eq" where id == "reset":
            model.send(.setOutputTone(Tone()))
        case "output-eq":
            // The word after the command is the list here, not an app.
            let bands = id.split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
            var tone = model.snapshot.outputTone
            tone.equalizerOn = !bands.isEmpty
            if !bands.isEmpty { tone.bands = Tone(bands: bands).bands }
            model.send(.setOutputTone(tone))
        case "output-balance":
            var tone = model.snapshot.outputTone
            tone.balance = Float(id) ?? 0
            model.send(.setOutputTone(tone))
        case "eq" where value == "reset":
            // Forgets the bands and the balance altogether.
            model.send(.setAppTone(id, Tone()))
        case "eq":
            // eq <app id> <ten gains in dB, comma separated>; none turns it off.
            let bands = value.split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
            var tone = model.snapshot.apps.first { $0.id == id }?.tone ?? Tone()
            tone.equalizerOn = !bands.isEmpty
            if !bands.isEmpty { tone.bands = Tone(bands: bands).bands }
            model.send(.setAppTone(id, tone))
        case "balance":
            var tone = model.snapshot.apps.first { $0.id == id }?.tone ?? Tone()
            tone.balance = Float(value) ?? 0
            model.send(.setAppTone(id, tone))
        case "also-outputs": model.send(.setAlsoOutputs(id.split(separator: "|").map(String.init)))
        case "app-also": model.send(.setAppAlsoOutputs(id, value.split(separator: "|").map(String.init)))
        case "output-volume": if let level = Float(value) { model.send(.setVolume(level, of: id)) }
        case "sample-rate": if let rate = Double(value) { model.send(.setSampleRate(rate, of: id)) }
        case "virtual":
            if let data = String(line.dropFirst("virtual ".count)).data(using: .utf8),
               let device = try? JSONDecoder().decode(VirtualDevice.self, from: data) {
                model.send(.setVirtualDevice(device))
            }
        case "virtual-remove": model.send(.removeVirtualDevice(id))
        case "microphone": model.send(.requestMicrophonePermission)
        case "routing": controller.onShowRouting()
        case "render": render(into: URL(fileURLWithPath: line.dropFirst("render ".count).description))
        default: break
        }
    }

    private func render(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let view = PanelRenderer.sheet(MixerView(model: model, showHidden: true), radius: Glass.panelCornerRadius)
            let hosted = PanelRenderer.host(view, appearance, &windows)
            // One turn of the run loop, so that the view has its data.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                PanelRenderer.write(hosted, to: folder.appendingPathComponent("live-panel-\(name).png"))
                self?.windows.removeAll { $0.contentView === hosted }
            }
        }

        let snapshot = model.snapshot
        var lines = [
            "permission: \(snapshot.capturePermission)",
            "output: \(model.device(snapshot.output.deviceUID)?.name ?? "none") level \(snapshot.output.level) muted \(snapshot.output.muted) control \(snapshot.output.control) software volume \(snapshot.softwareVolumeStatus)",
            "panel open: \(controller.panelFrame != nil)",
            "output meter: \(model.meters.reading(MeterBoard.outputKey))",
            "safe mode: \(snapshot.safeMode)",
            "output tone: \(snapshot.outputToneAvailable ? "available" : "unavailable") \(snapshot.outputTone.isFlat ? "flat" : "\(snapshot.outputTone.applied.bands) balance \(snapshot.outputTone.balance)")\(snapshot.outputTone != Tone() && snapshot.outputTone.isFlat ? " (remembered, off)" : "")",
            "profiles: \(snapshot.profiles), active \(snapshot.activeProfile ?? "none"), preferred outputs \(snapshot.outputPriority)",
            "also outputs: \(snapshot.alsoOutputs), stopped \(snapshot.alsoOutputsStopped)",
            "driver: \(snapshot.driver), microphone: \(snapshot.microphonePermission), routing stopped: \(snapshot.routingStopped)",
        ]
        for device in snapshot.virtualDevices {
            lines.append(
                "virtual \(device.name) [\(device.id)] channels \(device.channels) on \(device.isOn) open \(device.isOpen) "
                    + "sources \(device.sources.map { "\($0.id) volume \($0.volume) muted \($0.muted) links \($0.links.count)" }) "
                    + "monitors \(device.monitors.map { "\($0.deviceUID) volume \($0.volume) muted \($0.muted)" })"
            )
        }
        for app in snapshot.apps {
            let meter = model.meters.reading(app.id)
            lines.append(
                "\(app.name) [\(app.id)] volume \(app.volume) muted \(app.muted) status \(app.status) "
                    + "playing \(app.isPlaying) present \(app.isPresent) controllable \(app.isControllable) "
                    + "left alone \(app.exclusion.map { "\($0)" } ?? "no") pinned \(app.pinned) hidden \(app.hidden) "
                    + "output \(app.outputDeviceUID ?? "its own") tone \(app.tone.isFlat ? "flat" : "\(app.tone.applied.bands) balance \(app.tone.balance)") meter \(meter)"
            )
        }
        try? lines.joined(separator: "\n").write(
            to: folder.appendingPathComponent("live-state.txt"), atomically: true, encoding: .utf8
        )
    }
}
#endif
