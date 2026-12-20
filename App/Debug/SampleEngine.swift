#if DEBUG
import AppKit
import AudioEngine

/// Development aid (`--sample-data`): made-up devices and apps behind the
/// real panel, so its look and behaviour can be judged without playing,
/// capturing or changing any sound. Follows the engine's rules closely
/// enough for the panel to behave as it will.
final class SampleEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: EngineSnapshot
    private var listeners: [AsyncStream<EngineSnapshot>.Continuation] = []
    private let started = Date()

    /// `SAMPLE_DATA_ONLY`: a build that can do nothing else, whatever it is
    /// launched with. An app that has updated itself is opened again without
    /// its launch flags, and a trial must not end in a second real mixer.
    static var isAskedFor: Bool {
        #if SAMPLE_DATA_ONLY
        true
        #else
        CommandLine.arguments.contains("--sample-data")
        #endif
    }

    init(safeMode: Bool = false, driver: DriverState = .ready) {
        let devices = [
            DeviceInfo(uid: "speakers", name: "Mac mini Speakers", transport: .builtIn, outputChannels: 2, inputChannels: 0,
                       sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true,
                       sampleRates: [44_100, 48_000, 88_200, 96_000]),
            DeviceInfo(uid: "dell", name: "DELL U2723QE", transport: .displayPort, outputChannels: 2, inputChannels: 0,
                       sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true,
                       sampleRates: [32_000, 44_100, 48_000]),
            DeviceInfo(uid: "max", name: "AirPods Max", transport: .bluetooth, outputChannels: 2, inputChannels: 0,
                       sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true),
            DeviceInfo(uid: "headphones", name: "WH-1000XM5", transport: .bluetooth, outputChannels: 2, inputChannels: 0,
                       sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true),
            DeviceInfo(uid: "bt-speaker", name: "Kitchen Speaker", transport: .bluetooth, outputChannels: 2, inputChannels: 0,
                       sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true),
            DeviceInfo(uid: "mic", name: "Studio Display Microphone", transport: .usb, outputChannels: 0, inputChannels: 1,
                       sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: true, isAlive: true),
            DeviceInfo(uid: "usbmic", name: "USB Microphone", transport: .usb, outputChannels: 0, inputChannels: 1,
                       sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: true, isAlive: true),
        ]
        func app(
            _ id: String, _ name: String, volume: Float = 1, muted: Bool = false, pinned: Bool = false,
            hidden: Bool = false, exclusion: ExclusionReason? = nil, playing: Bool = true, present: Bool = true,
            status: SessionStatus = .inactive, controllable: Bool = true, output: DeviceUID? = nil,
            heardOn: DeviceUID? = nil
        ) -> AppState {
            AppState(
                id: id, name: name, mainPID: 0, volume: volume, muted: muted, pinned: pinned, hidden: hidden,
                exclusion: exclusion, isPlaying: playing, isPresent: present,
                status: status, isControllable: controllable, outputDeviceUID: output,
                heardOn: present ? output ?? heardOn ?? "dell" : nil
            )
        }
        snapshot = EngineSnapshot(
            devices: devices,
            output: EndpointState(deviceUID: "dell", level: 0.62, muted: false, control: .software),
            input: EndpointState(deviceUID: "mic", level: 0.8, muted: false, control: .hardware),
            systemOutputUID: "speakers", capturePermission: .granted,
            softwareVolumeStatus: .running, superVolumeKeysEnabled: true,
            apps: [
                app("com.apple.Music", "Music", volume: 0.8, pinned: true, status: .running, output: "max"),
                app("com.apple.QuickTimePlayerX", "QuickTime Player", pinned: true, playing: false, present: false),
                app("com.apple.FaceTime", "FaceTime", exclusion: .conferencing),
                {
                    // An equaliser in use, to show the mark on the row.
                    var chrome = app("com.google.Chrome", "Google Chrome", volume: 0.55, status: .running, output: "headphones")
                    chrome.tone = Tone(equalizerOn: true, bands: [5, 4, 2, 0, -1, -1, 0, 2, 3, 4], balance: -0.2)
                    return chrome
                }(),
                app("com.apple.MobileSMS", "Messages", volume: 0.7, muted: true, status: .running),
                app("com.apple.podcasts", "Podcasts", volume: 0.4, status: .quarantined(reason: "sample")),
                // Set to an output of its own in its own settings, not here.
                app("org.videolan.vlc", "VLC", volume: 0.9, status: .running, heardOn: "speakers"),
                app("com.apple.Safari", "Safari", status: .running, output: "speakers"),
                app("com.apple.TV", "TV", volume: 2.5, status: .running, output: "bt-speaker"),
                app("com.apple.VoiceMemos", "Voice Memos", controllable: false),
                app("com.apple.iCal", "Calendar", hidden: true, playing: false),
                app("com.apple.mail", "Mail", volume: 0.3, hidden: true, status: .running),
            ],
            safeMode: safeMode
        )
        snapshot.outputToneAvailable = !safeMode
        snapshot.alsoOutputs = ["bt-speaker"]
        snapshot.corrections = ["headphones": HeadphoneCorrection(
            name: "Sony WH-1000XM5", preamp: -6.2, filters: [.init(kind: .lowShelf, frequency: 105, gain: -4, q: 0.7)]
        )]
        snapshot.outputVolumes = devices.filter { $0.outputChannels > 0 }.map {
            EndpointState(deviceUID: $0.uid, level: 0.5, muted: false, control: $0.hasHardwareOutputVolume ? .hardware : .software)
        }
        snapshot.driver = driver
        snapshot.microphonePermission = .granted
        snapshot.virtualDevices = Self.virtualDevices
        showVirtualDevices()
        snapshot.outputTone = Tone(equalizerOn: true, bands: [3, 2, 1, 0, 0, 0, 0, 1, 2, 2])
    }

    /// The same devices as in the approved drawing of the routing window.
    private static let virtualDevices: [VirtualDevice] = {
        func app(_ id: String, _ name: String, _ volume: Float, to first: Int = 0) -> RoutingSource {
            RoutingSource(kind: .app, reference: id, name: name, volume: volume, links: [
                RouteLink(from: 0, to: first), RouteLink(from: 1, to: first + 1),
            ])
        }
        func input(_ uid: String, _ name: String, to channels: [Int]) -> RoutingSource {
            RoutingSource(kind: .input, reference: uid, name: name, channels: 1, links: Set(channels.map { RouteLink(from: 0, to: $0) }))
        }
        return [
            VirtualDevice(id: "stream", name: "Stream Mix", sources: [
                app("com.apple.Music", "Music", 0.7), input("mic", "Studio Display Microphone", to: [0, 1]),
                app("com.google.Chrome", "Google Chrome", 0.9),
            ], monitors: [RoutingMonitor(deviceUID: "max", name: "AirPods Max")]),
            VirtualDevice(id: "podcast", name: "Podcast", channels: 4, sources: [
                input("usbmic", "USB Microphone", to: [0]), input("mic", "Studio Display Microphone", to: [1]),
                app("com.apple.FaceTime", "FaceTime", 1, to: 2),
            ], monitors: [RoutingMonitor(deviceUID: "headphones", name: "WH-1000XM5", volume: 0.6)]),
            VirtualDevice(id: "recorder", name: "Call Recorder", isOn: false, sources: [
                app("com.apple.FaceTime", "FaceTime", 1), input("mic", "Studio Display Microphone", to: [0, 1]),
            ]),
        ]
    }()

    /// Those that are on are devices like any other.
    private func showVirtualDevices() {
        snapshot.devices.removeAll(where: \.isOurs)
        snapshot.devices += snapshot.virtualDevices.filter(\.isOn).map {
            DeviceInfo(uid: $0.uid, name: $0.name, transport: .virtual, outputChannels: $0.channels, inputChannels: $0.channels,
                       sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true)
        }
    }

    var backend: MixerBackend {
        MixerBackend(
            apply: { [self] in apply($0) },
            current: { [self] in lock.withLock { snapshot } },
            snapshots: { [self] in stream() },
            meters: { [self] in meters() },
            routingMeters: { [self] in routingMeters() }
        )
    }

    private func stream() -> AsyncStream<EngineSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: EngineSnapshot.self)
        lock.withLock {
            listeners.append(continuation)
            continuation.yield(snapshot)
        }
        return stream
    }

    private func apply(_ command: EngineCommand) {
        lock.withLock {
            let before = snapshot
            switch command {
            case let .selectDevice(uid, role):
                switch role {
                case .output:
                    snapshot.output.deviceUID = uid
                    snapshot.output.control = uid == "dell" ? .software : .hardware
                case .input: snapshot.input.deviceUID = uid
                case .systemOutput: snapshot.systemOutputUID = uid
                }
            case let .setOutputLevel(level, _):
                snapshot.output.level = min(1, max(0, level))
                if level > 0 { snapshot.output.muted = false }
            case let .setOutputMuted(muted, _): snapshot.output.muted = muted
            case let .setOutputTone(tone, _): snapshot.outputTone = tone
            case let .setCorrection(correction, uid): snapshot.corrections[uid] = correction
            case let .stepOutputLevel(steps, fine):
                snapshot.output.level = min(1, max(0, snapshot.output.level + Float(steps) / (fine ? 64 : 16)))
            case .toggleOutputMute: snapshot.output.muted.toggle()
            case let .stepVolume(uid, steps, fine):
                changeOutput(uid) {
                    $0.level = min(1, max(0, $0.level + Float(steps) / (fine ? 64 : 16)))
                    $0.muted = false
                }
            case let .toggleMute(uid): changeOutput(uid) { $0.muted.toggle() }
            case let .setSampleRate(rate, uid):
                snapshot.devices = snapshot.devices.map { $0.uid == uid ? $0.at(rate) : $0 }
            case let .setInputLevel(level): snapshot.input.level = min(1, max(0, level))
            case let .setInputMuted(muted): snapshot.input.muted = muted
            case let .setAppVolume(id, volume):
                change(id) {
                    $0.volume = min(BoostMapping.maximum, max(0, volume))
                    if volume > 0 { $0.muted = false }
                }
            case let .setAppMuted(id, muted): change(id) { $0.muted = muted }
            case let .setAppPinned(id, pinned): change(id) { $0.pinned = pinned }
            case let .setAppHidden(id, hidden): change(id) { $0.hidden = hidden }
            case let .setAppExcluded(id, excluded):
                change(id) { $0.exclusion = excluded ? .user : nil }
            case let .setVolume(level, uid): changeOutput(uid) { $0.level = level; $0.muted = false }
            case let .setAlsoOutputs(list): snapshot.alsoOutputs = list
            case let .setAppAlsoOutputs(id, list): change(id) { $0.alsoOutputs = list }
            case let .setAppOutput(id, uid): change(id) { $0.outputDeviceUID = uid }
            case let .retryApp(id): change(id) { $0.status = .running }
            case .leaveSafeMode: snapshot.safeMode = false
            case let .setOutputPriority(list): snapshot.outputPriority = list
            case let .setAppTone(id, tone): change(id) { $0.tone = tone }
            case let .saveProfile(name):
                snapshot.profiles = Array(Set(snapshot.profiles + [name])).sorted()
                snapshot.activeProfile = name
            case let .applyProfile(name): snapshot.activeProfile = name
            case let .deleteProfile(name): snapshot.profiles.removeAll { $0 == name }
            case let .setVirtualDevice(device):
                guard let device = device.sanitized() else { break }
                if let index = snapshot.virtualDevices.firstIndex(where: { $0.id == device.id }) {
                    snapshot.virtualDevices[index] = device
                } else {
                    snapshot.virtualDevices.append(device)
                }
                showVirtualDevices()
            case let .removeVirtualDevice(id):
                snapshot.virtualDevices.removeAll { $0.id == id }
                showVirtualDevices()
            case .requestMicrophonePermission, .retryVirtualDevice, .lookAtRouting: break
            case .requestCapturePermission, .retrySoftwareVolume, .setPanelOpen, .systemWillSleep, .systemDidWake:
                break
            }
            if snapshot != before { listeners.forEach { $0.yield(snapshot) } }
        }
    }

    /// Call with the lock held.
    private func changeOutput(_ uid: DeviceUID, _ edit: (inout EndpointState) -> Void) {
        guard let index = snapshot.outputVolumes.firstIndex(where: { $0.deviceUID == uid }) else { return }
        edit(&snapshot.outputVolumes[index])
    }

    /// Call with the lock held.
    private func change(_ id: String, _ edit: (inout AppState) -> Void) {
        guard let index = snapshot.apps.firstIndex(where: { $0.id == id }) else { return }
        edit(&snapshot.apps[index])
    }

    /// Levels that move like sound, after each app's volume, with the
    /// limiter's mark when a boost would run past full scale.
    private func meters() -> [String: MeterLevel] {
        let (apps, output) = lock.withLock { (snapshot.apps, snapshot.output) }
        let time = Date().timeIntervalSince(started)
        var levels: [String: MeterLevel] = [:]
        var loudest: Float = 0
        for (index, app) in apps.enumerated() where app.isPlaying && app.exclusion == nil && app.isControllable {
            let t = time + Double(index) * 7.31
            let beat = pow(1 - (t * 2).truncatingRemainder(dividingBy: 1), 2.2)
            let swell = (sin(t * 0.9) + 1) / 2
            // A boosted app is loud, so that yellow and red are seen too.
            let base: Float = app.volume >= 1 ? 0.45 : 0.05
            let raw = (base + Float(0.3 * beat + 0.2 * swell)) * Float.random(in: 0.85...1.1)
            let wanted = app.muted ? 0 : raw * BoostMapping.gain(forVolume: app.volume)
            let limited = wanted > 0.98
            let peak = min(0.98, wanted)
            levels[app.id] = MeterLevel(peak: peak, limiterReduction: limited ? 0.98 / wanted : 1)
            loudest = max(loudest, peak)
        }
        if output.control == .software {
            levels[MeterBoard.outputKey] = MeterLevel(peak: output.muted ? 0 : loudest * output.level)
        }
        return levels
    }
}

extension SampleEngine {
    private func routingMeters() -> [String: MeterLevel] {
        let devices = lock.withLock { snapshot.virtualDevices }.filter(\.isOn)
        let time = Date().timeIntervalSince(started)
        var levels: [String: MeterLevel] = [:]
        for device in devices {
            var loudest: Float = 0
            for (index, source) in device.sources.enumerated() where !source.muted && !source.links.isEmpty {
                let t = time + Double(index) * 5.17
                let beat = pow(1 - (t * 1.7).truncatingRemainder(dividingBy: 1), 2)
                let peak = (0.08 + Float(0.4 * beat + 0.2 * (sin(t) + 1) / 2)) * VolumeTaper.gain(forSlider: source.volume)
                levels[MeterBoard.key(source: source.id, into: device.uid)] = MeterLevel(peak: peak)
                loudest = max(loudest, peak)
            }
            for monitor in device.monitors where !monitor.muted {
                levels[MeterBoard.key(listeningTo: device.id, on: monitor.deviceUID)] =
                    MeterLevel(peak: loudest * VolumeTaper.gain(forSlider: monitor.volume))
            }
        }
        return levels
    }
}

extension DeviceInfo {
    fileprivate func at(_ rate: Double) -> DeviceInfo {
        DeviceInfo(
            uid: uid, name: name, transport: transport, outputChannels: outputChannels, inputChannels: inputChannels,
            sampleRate: rate, hasHardwareOutputVolume: hasHardwareOutputVolume,
            hasHardwareInputVolume: hasHardwareInputVolume, isAlive: isAlive, sampleRates: sampleRates
        )
    }
}
#endif
