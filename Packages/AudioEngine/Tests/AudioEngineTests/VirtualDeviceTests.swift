@testable import AudioEngine
import Foundation
import Testing

/// Virtual devices as they are kept, and as the driver is told of them.
@Suite struct VirtualDeviceTests {
    private func store() -> (ConfigStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (ConfigStore(directory: folder), folder)
    }

    private let full = VirtualDevice(
        id: "a", name: "מיקס לשידור", channels: 4, isOn: false, isOpen: true,
        sources: [
            RoutingSource(
                kind: .app, reference: "com.apple.Music", name: "Music", volume: 0.5, muted: true,
                links: [RouteLink(from: 0, to: 2), RouteLink(from: 1, to: 3)]
            ),
            RoutingSource(kind: .input, reference: "mic", name: "Mic", channels: 1, links: [RouteLink(from: 0, to: 0)]),
        ],
        monitors: [RoutingMonitor(deviceUID: "dell", name: "DELL", volume: 0.3)]
    )

    @Test func isKeptWhole() throws {
        let (store, _) = store()
        var config = Config()
        config.virtualDevices = [full, VirtualDevice(id: "b", name: "Other")]
        try store.save(config)
        #expect(store.load() == config)
    }

    @Test func settingsFromBeforeRoutingHaveNone() throws {
        let (store, folder) = store()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"version":3,"softwareVolume":{"dell":{"level":0.5,"muted":false}}}"#.utf8)
            .write(to: folder.appendingPathComponent("config.json"))
        let config = store.load()
        #expect(config.virtualDevices.isEmpty)
        #expect(config.softwareVolume["dell"]?.level == 0.5)
    }

    @Test func whatCannotBeReadCostsOnlyItself() throws {
        let (store, folder) = store()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"""
        {"version":3,"softwareVolume":{},"virtualDevices":[
          7, {"name":"no identity"},
          {"id":"a","name":"Kept","channels":"many","sources":[
            {"kind":"spaceship","reference":"x"},
            {"kind":"app","reference":"music","name":"Music","channels":2,"volume":1,"muted":false,"links":[{"from":0,"to":0}]}
          ],"monitors":[{"deviceUID":5}]}
        ]}
        """#.utf8).write(to: folder.appendingPathComponent("config.json"))
        let devices = store.load().virtualDevices
        #expect(devices.map(\.name) == ["Kept"])
        #expect(devices.first?.channels == 2)
        #expect(devices.first?.sources.map(\.id) == ["app:music"])
        #expect(devices.first?.monitors.isEmpty == true)
    }

    @Test func isBroughtInRange() throws {
        var device = full
        device.name = "  \n"
        device.channels = 1_000
        device.sources[0].volume = .nan
        device.sources[0].channels = 9
        device.sources.append(device.sources[1])
        device.monitors.append(device.monitors[0])
        let clean = try #require(device.sanitized())
        #expect(clean.name == "Virtual Device")
        #expect(clean.channels == 64)
        #expect(clean.sources.count == 2)
        #expect(clean.sources[0].volume == 0)
        #expect(clean.sources[0].channels == 2)
        #expect(clean.monitors.count == 1)
        #expect(VirtualDevice(id: "", name: "x").sanitized() == nil)
    }

    /// The driver counts differently, and must never have to cut a name.
    @Test func aNameOfEmojiFitsTheDriver() throws {
        let name = try #require(VirtualDevice(id: "a", name: String(repeating: "👨‍👩‍👧‍👦", count: 64)).sanitized()?.name)
        #expect(name.utf16.count <= 128)
        #expect(name.allSatisfy { $0 == "👨‍👩‍👧‍👦" })
    }

    /// Made smaller, a device lets go of what no longer fits.
    @Test func connectionsToChannelsThatAreGoneAreLetGo() throws {
        var device = full
        device.channels = 3
        #expect(device.sanitized()?.sources[0].links == [RouteLink(from: 0, to: 2)])
    }

    @Test func aSourceStartsOnTheFirstTwoChannels() {
        #expect(RoutingSource.firstLinks(channels: 2, into: 4) == [RouteLink(from: 0, to: 0), RouteLink(from: 1, to: 1)])
        #expect(RoutingSource.firstLinks(channels: 1, into: 2) == [RouteLink(from: 0, to: 0), RouteLink(from: 0, to: 1)])
        #expect(RoutingSource.firstLinks(channels: 8, into: 2).count == 2)
        #expect(RoutingSource.firstLinks(channels: 2, into: 1) == [RouteLink(from: 0, to: 0), RouteLink(from: 1, to: 0)])
    }

    @Test func theDriversListSurvivesTheWayThereAndBack() throws {
        let devices = [PublishedDevice(full), PublishedDevice(uid: "dev.wavelane.virtual.b", name: "<&\">", channels: 64, isOpen: false)]
        #expect(DriverProtocol.devices(from: try DriverProtocol.text(for: devices)) == devices)
        #expect(DriverProtocol.devices(from: try DriverProtocol.text(for: [])) == [])
        #expect(DriverProtocol.devices(from: "") == nil)
    }
}
