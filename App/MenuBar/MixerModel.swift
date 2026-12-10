import AudioEngine
import Observation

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

    init(engine: Engine) {
        // One consumer, so commands reach the engine in the order they were sent.
        let (stream, continuation) = AsyncStream.makeStream(of: Request.self)
        commands = continuation
        Task {
            for await request in stream {
                await engine.apply(request.command)
                if let completion = request.completion { completion(await engine.currentSnapshot()) }
            }
        }
        Task { [weak self] in
            for await snapshot in engine.snapshots {
                guard let self else { return }
                self.snapshot = snapshot
                self.onSnapshot?(snapshot)
            }
        }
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

    var outputDevices: [DeviceInfo] { snapshot.devices.filter { $0.outputChannels > 0 } }
    var inputDevices: [DeviceInfo] { snapshot.devices.filter { $0.inputChannels > 0 } }

    func device(_ uid: DeviceUID?) -> DeviceInfo? {
        guard let uid else { return nil }
        return snapshot.devices.first { $0.uid == uid }
    }
}
