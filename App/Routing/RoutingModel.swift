import AudioEngine
import Foundation
import Observation

enum RoutingEditor: String, CaseIterable, Identifiable {
    case list, cables, matrix
    var id: String { rawValue }

    var label: String {
        switch self {
        case .list: "List"
        case .cables: "Cables"
        case .matrix: "Matrix"
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .cables: "point.topleft.down.to.point.bottomright.curvepath"
        case .matrix: "square.grid.3x3"
        }
    }
}

/// An end of a possible connection, for the cables.
enum RoutePort: Hashable {
    case source(id: String, channel: Int)
    case device(channel: Int)
}

/// What the routing window shows, and the one way it changes anything: every
/// change is made here at once, so that nothing lags behind the hand, and
/// sent to the engine as the device's new state.
@MainActor @Observable
final class RoutingModel {
    static let editorKey = "routingEditor"

    let mixer: MixerModel
    @ObservationIgnored private let defaults: UserDefaults?

    var selectedID: String? { didSet { armed = nil } }
    var editor: RoutingEditor {
        didSet {
            armed = nil
            defaults?.set(editor.rawValue, forKey: Self.editorKey)
        }
    }
    /// The port clicked first among the cables, waiting for its other end.
    var armed: RoutePort?

    /// The devices as they are here, from the first change on. This window
    /// is the only place that changes them.
    private var draft: [VirtualDevice]?
    @ObservationIgnored private var unanswered = 0
    @ObservationIgnored private var isDragging = false

    init(mixer: MixerModel, defaults: UserDefaults? = nil) {
        self.mixer = mixer
        self.defaults = defaults
        editor = defaults?.string(forKey: Self.editorKey).flatMap(RoutingEditor.init) ?? .list
    }

    var devices: [VirtualDevice] { draft ?? mixer.snapshot.virtualDevices }
    var selected: VirtualDevice? { devices.first { $0.id == selectedID } ?? devices.first }
    var canAddDevice: Bool { devices.count < VirtualDevice.limit }

    // MARK: Devices

    func addDevice() {
        guard canAddDevice else { return }
        let device = VirtualDevice(name: RoutingWords.newName(among: devices.map(\.name)))
        draft = devices + [device]
        selectedID = device.id
        send(.setVirtualDevice(device))
    }

    func removeDevice(_ id: String) {
        let index = devices.firstIndex { $0.id == id }
        let wasSelected = selected?.id == id
        draft = devices.filter { $0.id != id }
        // The one that takes its place in the list, or the last.
        if wasSelected, let index, !devices.isEmpty { selectedID = devices[min(index, devices.count - 1)].id }
        send(.removeVirtualDevice(id))
    }

    func change(_ id: String, _ edit: (inout VirtualDevice) -> Void) {
        guard let device = edited(id, edit) else { return }
        send(.setVirtualDevice(device))
    }

    /// Changes the draft; nil when that changed nothing.
    private func edited(_ id: String, _ edit: (inout VirtualDevice) -> Void) -> VirtualDevice? {
        var list = devices
        guard let index = list.firstIndex(where: { $0.id == id }) else { return nil }
        var device = list[index]
        edit(&device)
        guard let device = device.sanitized(), device != list[index] else { return nil }
        list[index] = device
        draft = list
        return device
    }

    private func send(_ command: EngineCommand) {
        // What a slider still holds back is older than this.
        mixer.flushThrottled()
        unanswered += 1
        mixer.send(command) { [weak self] answer in
            guard let self else { return }
            unanswered -= 1
            if unanswered == 0, !isDragging { draft = answer.virtualDevices }
        }
    }

    // MARK: Sources

    func add(_ source: RoutingSource, to id: String) {
        change(id) { device in
            guard !device.sources.contains(where: { $0.id == source.id }) else { return }
            device.sources.append(source)
        }
    }

    func addApp(_ bundleID: String, name: String, to device: VirtualDevice) {
        add(RoutingSource(
            kind: .app, reference: bundleID, name: name,
            links: RoutingSource.firstLinks(channels: 2, into: device.channels)
        ), to: device.id)
    }

    func addInput(_ input: DeviceInfo, to device: VirtualDevice) {
        let channels = min(VirtualDevice.channelLimit, max(1, input.inputChannels))
        add(RoutingSource(
            kind: .input, reference: input.uid, name: input.name, channels: channels,
            links: RoutingSource.firstLinks(channels: channels, into: device.channels)
        ), to: device.id)
    }

    func changeSource(_ source: String, of id: String, _ edit: (inout RoutingSource) -> Void) {
        change(id) { device in
            guard let index = device.sources.firstIndex(where: { $0.id == source }) else { return }
            edit(&device.sources[index])
        }
    }

    func removeSource(_ source: String, of id: String) {
        armed = nil
        change(id) { $0.sources.removeAll { $0.id == source } }
    }

    func toggle(_ link: RouteLink, ofSource source: String, in id: String) {
        changeSource(source, of: id) { $0.links.formSymmetricDifference([link]) }
    }

    /// A click on a port: the first picks it up, the second, on the other
    /// side, connects the two or parts them.
    func click(_ port: RoutePort, in id: String) {
        guard let first = armed else {
            armed = port
            return
        }
        switch (first, port) {
        case let (.source(source, from), .device(to)), let (.device(to), .source(source, from)):
            armed = nil
            toggle(RouteLink(from: from, to: to), ofSource: source, in: id)
        default:
            armed = first == port ? nil : port
        }
    }

    // MARK: Listeners

    func addMonitor(_ output: DeviceInfo, to id: String) {
        change(id) { device in
            guard !device.monitors.contains(where: { $0.deviceUID == output.uid }) else { return }
            device.monitors.append(RoutingMonitor(deviceUID: output.uid, name: output.name))
        }
    }

    func changeMonitor(_ monitor: String, of id: String, _ edit: (inout RoutingMonitor) -> Void) {
        change(id) { device in
            guard let index = device.monitors.firstIndex(where: { $0.id == monitor }) else { return }
            edit(&device.monitors[index])
        }
    }

    func removeMonitor(_ monitor: String, of id: String) {
        change(id) { $0.monitors.removeAll { $0.id == monitor } }
    }

    // MARK: Sliders

    func drag(_ id: String, _ edit: (inout VirtualDevice) -> Void) {
        guard let device = edited(id, edit) else { return }
        mixer.sendThrottled(.setVirtualDevice(device), key: "routing:\(id)")
    }

    func dragSource(_ source: String, of id: String, to volume: Double) {
        drag(id) { device in
            guard let index = device.sources.firstIndex(where: { $0.id == source }) else { return }
            device.sources[index].volume = Float(volume)
            // As in the panel: turning it up is asking to hear it.
            if volume > 0 { device.sources[index].muted = false }
        }
    }

    func dragMonitor(_ monitor: String, of id: String, to volume: Double) {
        drag(id) { device in
            guard let index = device.monitors.firstIndex(where: { $0.id == monitor }) else { return }
            device.monitors[index].volume = Float(volume)
            if volume > 0 { device.monitors[index].muted = false }
        }
    }

    func dragging(_ began: Bool, of id: String) {
        isDragging = began
        guard !began, let device = devices.first(where: { $0.id == id }) else { return }
        send(.setVirtualDevice(device))
    }

    // MARK: What there is to choose from

    /// Never our own devices: what goes in would come round again.
    var inputs: [DeviceInfo] { mixer.inputDevices(keeping: nil).filter { !$0.isOurs } }
    var outputs: [DeviceInfo] { mixer.outputDevices(keeping: nil).filter { !$0.isOurs } }
    var apps: [AppState] { mixer.snapshot.apps.filter { !$0.hidden } }

    /// The outputs this device can be listened to on.
    func outputs(for device: VirtualDevice) -> [DeviceInfo] {
        outputs.filter { output in
            !device.monitors.contains { $0.deviceUID == output.uid } && !RoutingPlanner.goesRound(output, device)
        }
    }

    /// The sources that are heard on this output anyway, where they play by
    /// themselves: with the device listened to there, they are heard twice.
    func heardTwice(on monitor: RoutingMonitor, of device: VirtualDevice) -> [String] {
        guard device.isOn, !monitor.muted else { return [] }
        let snapshot = mixer.snapshot
        return device.sources.filter { source in
            guard source.kind == .app, !source.muted, !source.links.isEmpty,
                  let app = snapshot.apps.first(where: { $0.id == source.reference }),
                  app.isPresent, !app.muted else { return false }
            return (app.outputDeviceUID ?? snapshot.output.deviceUID) == monitor.deviceUID
        }.map(\.name)
    }

    // MARK: Levels

    private var meters: MeterModel { mixer.routingMeters }

    func reading(of source: RoutingSource, in device: VirtualDevice) -> MeterReading {
        device.isOn ? meters.reading(MeterBoard.key(source: source.id, into: device.uid)) : .silent
    }

    func reading(of monitor: RoutingMonitor, of device: VirtualDevice) -> MeterReading {
        device.isOn ? meters.reading(MeterBoard.key(listeningTo: device.id, on: monitor.deviceUID)) : .silent
    }

    /// What arrives at one of the device's channels.
    func level(ofChannel channel: Int, of device: VirtualDevice) -> MeterReading {
        loudest(device.sources.filter { $0.links.contains { $0.to == channel } }, in: device)
    }

    func level(of device: VirtualDevice) -> MeterReading {
        loudest(device.sources.filter { !$0.links.isEmpty }, in: device)
    }

    private func loudest(_ sources: [RoutingSource], in device: VirtualDevice) -> MeterReading {
        sources.map { reading(of: $0, in: device) }.max { $0.position < $1.position } ?? .silent
    }
}
