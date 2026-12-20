import AudioEngine
import Observation

/// What the panel talks to: the engine, or in development a stand-in that
/// touches no audio at all.
struct MixerBackend: Sendable {
    var apply: @Sendable (EngineCommand) async -> Void
    var current: @Sendable () async -> EngineSnapshot
    var snapshots: @Sendable () -> AsyncStream<EngineSnapshot>
    /// Level meters, read around the engine; see `MeterBoard`.
    var meters: @Sendable () -> [String: MeterLevel]
    /// The same for the virtual devices; see `MeterBoard.readRouting`.
    var routingMeters: @Sendable () -> [String: MeterLevel] = { [:] }
}

extension MixerBackend {
    init(engine: Engine) {
        self.init(
            apply: { await engine.apply($0) },
            current: { await engine.currentSnapshot() },
            snapshots: { engine.snapshots },
            meters: { engine.meters.read() },
            routingMeters: { engine.meters.readRouting() }
        )
    }
}

/// What the panel shows and the one way it changes anything: by sending the
/// engine a command. The UI never touches audio itself.
@MainActor @Observable
final class MixerModel {
    private(set) var snapshot = EngineSnapshot(
        devices: [],
        output: EndpointState(deviceUID: nil, level: 0, muted: false, control: .unavailable),
        input: EndpointState(deviceUID: nil, level: 0, muted: false, control: .unavailable),
        systemOutputUID: nil, capturePermission: .notRequested,
        softwareVolumeStatus: .inactive, superVolumeKeysEnabled: true
    )

    /// Called on every new snapshot, for things outside SwiftUI (the status item).
    @ObservationIgnored var onSnapshot: ((EngineSnapshot) -> Void)?

    private typealias Request = (command: EngineCommand, completion: (@MainActor (EngineSnapshot) -> Void)?)
    @ObservationIgnored private let commands: AsyncStream<Request>.Continuation
    @ObservationIgnored private var throttled: [String: EngineCommand] = [:]
    @ObservationIgnored private var lastThrottledSend: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    static let throttleInterval: Duration = .milliseconds(30)

    /// The panel's level meters; they run only while it is on screen.
    let meters: MeterModel
    /// The routing window's; they run only while that is on screen.
    let routingMeters: MeterModel
    let presets: SavedPresets
    let volumeKeys: VolumeKeys
    let shortcuts: Shortcuts
    let alertVolume: AlertVolume
    let hiddenDevices: HiddenDevices
    /// Nil in a build that cannot update itself.
    var updates: Updates?

    /// The snapshot as the engine gave it; see `AppPresentation`.
    @ObservationIgnored private var engineSnapshot: EngineSnapshot?
    @ObservationIgnored private let runningApps: RunningApps?

    convenience init(engine: Engine) {
        self.init(
            backend: MixerBackend(engine: engine), runningApps: RunningApps(), presets: SavedPresets(defaults: .standard),
            volumeKeys: VolumeKeys(defaults: .standard), shortcuts: Shortcuts(defaults: .standard),
            alertVolume: AlertVolume(store: .system, defaults: .standard),
            hiddenDevices: HiddenDevices(defaults: .standard)
        )
    }

    /// Without `runningApps`, an app is open when the engine says so.
    init(
        backend: MixerBackend, runningApps: RunningApps? = nil, presets: SavedPresets? = nil,
        volumeKeys: VolumeKeys? = nil, shortcuts: Shortcuts? = nil, alertVolume: AlertVolume? = nil,
        hiddenDevices: HiddenDevices? = nil
    ) {
        self.runningApps = runningApps
        self.presets = presets ?? SavedPresets()
        self.volumeKeys = volumeKeys ?? VolumeKeys()
        self.shortcuts = shortcuts ?? Shortcuts()
        self.alertVolume = alertVolume ?? AlertVolume(store: .inMemory(0.4))
        self.hiddenDevices = hiddenDevices ?? HiddenDevices()
        meters = MeterModel(source: backend.meters)
        routingMeters = MeterModel(source: backend.routingMeters)
        // One consumer, so commands reach the engine in the order they were sent.
        let (stream, continuation) = AsyncStream.makeStream(of: Request.self)
        commands = continuation
        Task {
            for await request in stream {
                await backend.apply(request.command)
                if let completion = request.completion { completion(await backend.current()) }
            }
        }
        Task { [weak self] in
            for await snapshot in backend.snapshots() {
                guard let self else { return }
                self.engineSnapshot = snapshot
                self.present()
            }
        }
        runningApps?.onChange = { [weak self] in self?.present() }
        self.hiddenDevices.onChange = { [weak self] in self?.present() }
    }

    private func present() {
        guard var shown = engineSnapshot else { return }
        shown.apps = AppPresentation.rows(shown.apps, running: runningApps?.identifiers ?? [], name: AppNames.installed)
        // Not among what the volume keys can be put on either.
        shown.outputVolumes.removeAll { volume in
            volume.deviceUID.map { $0 != shown.output.deviceUID && !shown.alsoOutputs.contains($0) && hiddenDevices.contains($0) } ?? false
        }
        volumeKeys.notePlaying(shown.apps)
        guard shown != snapshot else { return }
        snapshot = shown
        onSnapshot?(shown)
    }

    /// `completion` gets the state as it is once the command has been carried
    /// out, whether or not anything changed.
    func send(_ command: EngineCommand, completion: (@MainActor (EngineSnapshot) -> Void)? = nil) {
        commands.yield((command, completion))
    }

    /// For a control that fires continuously (a slider being dragged): sends at
    /// most one command per 30 ms for `key`, always ending with the latest.
    func sendThrottled(_ command: EngineCommand, key: String) {
        let now = ContinuousClock.now
        if let last = lastThrottledSend[key], last.duration(to: now) < Self.throttleInterval {
            throttled[key] = command
            guard flushTask == nil else { return }
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: Self.throttleInterval)
                self?.flushThrottled()
            }
        } else {
            throttled[key] = nil
            lastThrottledSend[key] = now
            send(command)
        }
    }

    /// Sends whatever a throttled control still holds back. Call on release.
    func flushThrottled() {
        flushTask?.cancel()
        flushTask = nil
        let now = ContinuousClock.now
        for (key, command) in throttled {
            lastThrottledSend[key] = now
            send(command)
        }
        throttled.removeAll()
    }

    /// The outputs to offer where `used` is the one chosen now.
    func outputDevices(keeping used: DeviceUID?) -> [DeviceInfo] {
        hiddenDevices.offered(snapshot.devices.filter { $0.outputChannels > 0 }, keeping: used)
    }

    /// The outputs the whole Mac can play to: a virtual device that is closed
    /// to other apps is not one of them.
    func systemOutputs(keeping used: DeviceUID?) -> [DeviceInfo] {
        let closed = Set(snapshot.virtualDevices.filter { !$0.isOpen }.map(\.uid))
        return outputDevices(keeping: used).filter { !closed.contains($0.uid) || $0.uid == used }
    }

    /// The outputs that can play along with `first`: those offered, and any
    /// that does already.
    func alsoOutputs(_ chosen: [DeviceUID], first: DeviceUID?) -> AlsoOutputChoices {
        AlsoOutputChoices(
            chosen: chosen,
            devices: snapshot.devices.filter { chosen.contains($0.uid) || !hiddenDevices.contains($0.uid) }, first: first
        )
    }

    func inputDevices(keeping used: DeviceUID?) -> [DeviceInfo] {
        hiddenDevices.offered(snapshot.devices.filter { $0.inputChannels > 0 }, keeping: used)
    }

    func device(_ uid: DeviceUID?) -> DeviceInfo? {
        guard let uid else { return nil }
        return snapshot.devices.first { $0.uid == uid }
    }
}
