/// The sessions that carry sound into the virtual devices, and out of them
/// to whoever listens. Pure, and a part of `GraphPlanner`'s plan.
public enum RoutingPlanner {
    /// The virtual devices each app is a source of, connected or not at all:
    /// only where a session of its own will really carry it.
    static func feeds(config: Config, snapshot: HALSnapshot) -> [String: Set<DeviceUID>] {
        present(config, snapshot).reduce(into: [:]) { result, device in
            for source in device.sources where source.kind == .app && !source.links.isEmpty {
                result[source.reference, default: []].insert(device.uid)
            }
        }
    }

    /// `muters`: for each app, who silences it; see `AudibilityArbiter`.
    static func wants(
        config: Config, snapshot: HALSnapshot, groups: [AppGroup], muters: [String: AudibilityArbiter.Muter]
    ) -> [SessionSpec] {
        var specs: [SessionSpec] = []
        for device in present(config, snapshot) {
            for source in device.sources {
                var processes: [Int32] = []
                var inputUID: DeviceUID?
                var mutes = false
                switch source.kind {
                case .app:
                    guard let group = groups.first(where: { $0.bundleID == source.reference }), !group.pids.isEmpty else { continue }
                    processes = group.pids
                    mutes = muters[source.reference] == .feed(device.uid)
                case .input:
                    // Never one of our own: what goes in would come round.
                    guard let input = snapshot.device(source.reference), input.isAlive, input.inputChannels > 0,
                          !input.isOurs else { continue }
                    inputUID = input.uid
                }
                let routes = routes(source.links, channels: device.channels)
                // Nothing connected: nothing to carry, and no microphone to
                // open. A feed that silences the app stays all the same.
                guard mutes || routes.contains(where: { $0 != 0 }) else { continue }
                specs.append(SessionSpec(
                    kind: .feed, deviceUID: device.uid, sampleRate: VirtualDevice.sampleRate,
                    gain: source.muted ? 0 : VolumeTaper.gain(forSlider: source.volume), processes: processes,
                    routing: .init(
                        sourceID: source.id, inputUID: inputUID, deviceChannels: device.channels, routes: routes,
                        mutes: mutes
                    )
                ))
            }
            for monitor in device.monitors {
                guard let output = snapshot.device(monitor.deviceUID), output.isAlive, output.outputChannels > 0,
                      !output.isOurs, output.sampleRate.isFinite, output.sampleRate >= 1,
                      !goesRound(output, device) else { continue }
                let mixedToOne = output.outputChannels == 1 && device.channels > 1
                let gain = (monitor.muted ? 0 : VolumeTaper.gain(forSlider: monitor.volume)) * (mixedToOne ? 0.5 : 1)
                specs.append(SessionSpec(
                    kind: .monitor, deviceUID: output.uid, sampleRate: output.sampleRate,
                    // Nothing else turns this down on that output: our own
                    // sound is left out of the output's session.
                    gain: gain * GraphPlanner.softwareGain(
                        of: output, config: config, inUse: output.uid == snapshot.defaultOutput
                    ),
                    outputTone: GraphPlanner.outputTone(of: output, config: config),
                    correction: GraphPlanner.correction(of: output, config: config),
                    sourceUID: device.uid,
                    routing: .init(
                        sourceID: device.id, inputUID: device.uid, deviceChannels: device.channels,
                        routes: foldDown(device.channels, outputs: output.outputChannels), mutes: false
                    )
                ))
            }
        }
        return specs
    }

    /// The devices that are on, and that the driver has really made, in the
    /// size that is wanted: between one size and another there is a moment.
    private static func present(_ config: Config, _ snapshot: HALSnapshot) -> [VirtualDevice] {
        config.virtualDevices.filter { device in
            guard device.isOn, let found = snapshot.device(device.uid) else { return false }
            return found.isAlive && found.outputChannels == device.channels && found.inputChannels == device.channels
        }
    }

    /// Another maker's loopback device gives back what is played into it:
    /// as a source and a listener of one device it would go round for ever.
    /// A headset that is both is no loop.
    public static func goesRound(_ output: DeviceInfo, _ device: VirtualDevice) -> Bool {
        output.transport == .virtual && device.sources.contains { $0.kind == .input && $0.reference == output.uid }
    }

    /// For each channel of the device, the source channels that go to it.
    static func routes(_ links: Set<RouteLink>, channels: Int) -> [UInt64] {
        var routes = [UInt64](repeating: 0, count: channels)
        for link in links where routes.indices.contains(link.to) && (0..<VirtualDevice.channelLimit).contains(link.from) {
            routes[link.to] |= 1 << UInt64(link.from)
        }
        return routes
    }

    /// What is heard of a device on a pair of ears: every odd channel on the
    /// left and every even one on the right, and a single one on both.
    /// An output with one channel gets all of them.
    static func foldDown(_ channels: Int, outputs: Int = 2) -> [UInt64] {
        if outputs == 1 { return [(0..<min(channels, VirtualDevice.channelLimit)).reduce(0) { $0 | 1 << UInt64($1) }] }
        guard channels > 1 else { return [1, 1] }
        return [0, 1].map { side in
            stride(from: side, to: min(channels, VirtualDevice.channelLimit), by: 2).reduce(0) { $0 | 1 << UInt64($1) }
        }
    }
}
