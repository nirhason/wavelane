import AppKit
import Observation
import SwiftUI

// Sample data for the routing window: virtual devices, what feeds them and
// where they are listened to. Made up, like everything else in the gallery.

/// One connection: a source's channel into one of the device's channels.
struct RouteLink: Hashable {
    let from: Int
    let to: Int
}

/// An end of a possible connection, for the cable view.
enum RoutePort: Hashable {
    case source(id: String, channel: Int)
    case device(channel: Int)
}

@MainActor @Observable
final class SampleSource: Identifiable {
    let id: String
    let name: String
    /// "App" or "Input".
    let kind: String
    let icon: NSImage?
    let symbol: String
    /// One name per channel the source has: L and R, or a single one.
    let channelNames: [String]
    let level: @MainActor () -> Double

    var volume = 1.0
    var muted = false
    var links: Set<RouteLink>

    init(
        id: String, name: String, kind: String, icon: NSImage?, symbol: String, channelNames: [String],
        volume: Double = 1, links: Set<RouteLink>, level: @escaping @MainActor () -> Double
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.icon = icon
        self.symbol = symbol
        self.channelNames = channelNames
        self.volume = volume
        self.links = links
        self.level = level
    }

    /// What reaches the device from this source, 0…1.
    var sentLevel: Double { muted ? 0 : level() * pow(volume, 0.7) }

    /// The plain-words version of the links, for the list view.
    var destination: String {
        if links.isEmpty { return "Not connected" }
        let sorted = links.sorted { ($0.from, $0.to) < ($1.from, $1.to) }
        if channelNames.count == 2, sorted.count == 2, sorted[0].from == 0, sorted[1].from == 1,
           sorted[1].to == sorted[0].to + 1 {
            return "Channels \(sorted[0].to + 1)–\(sorted[1].to + 1)"
        }
        let targets = Set(links.map(\.to)).sorted().map { String($0 + 1) }
        if targets.count == 1 { return "Channel \(targets[0])" }
        if channelNames.count == 1 { return "Channels " + targets.joined(separator: " & ") }
        return "Custom"
    }
}

@MainActor @Observable
final class SampleMonitor: Identifiable {
    let id: String
    var deviceID: String
    var volume: Double
    var muted = false

    init(id: String, deviceID: String, volume: Double) {
        self.id = id
        self.deviceID = deviceID
        self.volume = volume
    }
}

@MainActor @Observable
final class SampleVirtualDevice: Identifiable {
    let id: String
    var name: String
    var channels: Int
    var enabled = true
    /// Whether other apps may play into the device, besides what is routed here.
    var passThru = false
    var sources: [SampleSource]
    var monitors: [SampleMonitor]

    init(id: String, name: String, channels: Int, sources: [SampleSource], monitors: [SampleMonitor]) {
        self.id = id
        self.name = name
        self.channels = channels
        self.sources = sources
        self.monitors = monitors
    }

    /// The level arriving at one of the device's channels.
    func level(ofChannel channel: Int) -> Double {
        guard enabled else { return 0 }
        return sources.reduce(0) { highest, source in
            source.links.contains { $0.to == channel } ? max(highest, source.sentLevel) : highest
        }
    }

    var level: Double { (0..<channels).map(level(ofChannel:)).max() ?? 0 }

    func setChannels(_ count: Int) {
        channels = count
        for source in sources { source.links = source.links.filter { $0.to < count } }
    }

    func toggle(_ link: RouteLink, of source: SampleSource) {
        if source.links.contains(link) { source.links.remove(link) } else { source.links.insert(link) }
    }
}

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

@MainActor @Observable
final class SampleRouting {
    let mixer: SampleMixer
    let meters: SampleMeters
    var devices: [SampleVirtualDevice] = []
    var selectedID = ""
    var editor: RoutingEditor = .list
    /// The port clicked first in the cable view, waiting for its other end.
    var armed: RoutePort?

    init(mixer: SampleMixer, meters: SampleMeters) {
        self.mixer = mixer
        self.meters = meters

        let stream = SampleVirtualDevice(
            id: "stream", name: "Stream Mix", channels: 2,
            sources: [
                appSource(0, volume: 0.7, to: 0),
                inputSource(0, mono: true, links: [RouteLink(from: 0, to: 0), RouteLink(from: 0, to: 1)]),
                appSource(1, volume: 0.9, to: 0),
            ],
            monitors: [SampleMonitor(id: "m1", deviceID: "airpods", volume: 0.8)]
        )
        let podcast = SampleVirtualDevice(
            id: "podcast", name: "Podcast", channels: 4,
            sources: [
                inputSource(2, mono: true, links: [RouteLink(from: 0, to: 0)]),
                inputSource(0, mono: true, links: [RouteLink(from: 0, to: 1)]),
                appSource(4, volume: 1, to: 2),
            ],
            monitors: [SampleMonitor(id: "m2", deviceID: "interface", volume: 0.6)]
        )
        let recorder = SampleVirtualDevice(
            id: "recorder", name: "Call Recorder", channels: 2,
            sources: [appSource(4, volume: 1, to: 0), inputSource(0, mono: true, links: [RouteLink(from: 0, to: 0), RouteLink(from: 0, to: 1)])],
            monitors: []
        )
        recorder.enabled = false
        devices = [stream, podcast, recorder]
        selectedID = stream.id
    }

    var selected: SampleVirtualDevice? { devices.first { $0.id == selectedID } }
    var physicalInputs: [SampleDevice] { mixer.inputs.filter { !$0.id.hasPrefix("v-") } }
    var physicalOutputs: [SampleDevice] { mixer.outputs.filter { !$0.id.hasPrefix("v-") } }

    // MARK: Sources that can be added

    func appSource(_ index: Int, volume: Double, to channel: Int) -> SampleSource {
        let app = mixer.apps[min(index, mixer.apps.count - 1)]
        let meters = meters
        return SampleSource(
            id: "app-\(app.id)-\(UUID().uuidString.prefix(4))", name: app.name, kind: "App", icon: app.icon,
            symbol: "app", channelNames: ["L", "R"], volume: volume,
            links: [RouteLink(from: 0, to: channel), RouteLink(from: 1, to: channel + 1)],
            level: { meters.level(of: app) }
        )
    }

    func inputSource(_ index: Int, mono: Bool, links: Set<RouteLink>) -> SampleSource {
        // Physical inputs only: a virtual device is not offered as its own source.
        let device = physicalInputs[min(index, physicalInputs.count - 1)]
        let meters = meters
        return SampleSource(
            id: "in-\(device.id)-\(UUID().uuidString.prefix(4))", name: device.name, kind: "Input", icon: nil,
            symbol: device.symbol, channelNames: mono ? ["1"] : ["L", "R"], links: links,
            level: { meters.input }
        )
    }

    // MARK: Actions

    func addDevice() {
        let device = SampleVirtualDevice(
            id: "new-\(devices.count)", name: "New Device \(devices.count - 2)", channels: 2, sources: [], monitors: []
        )
        devices.append(device)
        selectedID = device.id
    }

    /// A click on a port in the cable view: the first click arms it, the
    /// second on the other side connects or disconnects the two.
    func click(_ port: RoutePort, in device: SampleVirtualDevice) {
        guard let first = armed else {
            armed = port
            return
        }
        switch (first, port) {
        case let (.source(id, from), .device(to)), let (.device(to), .source(id, from)):
            if let source = device.sources.first(where: { $0.id == id }) {
                device.toggle(RouteLink(from: from, to: to), of: source)
            }
            armed = nil
        default:
            armed = first == port ? nil : port
        }
    }
}
