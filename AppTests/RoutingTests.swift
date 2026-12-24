import AudioEngine
import Foundation
@testable import MenuBarApp
import Testing

@Suite struct RoutingWordsTests {
    private func link(_ from: Int, _ to: Int) -> RouteLink { RouteLink(from: from, to: to) }

    @Test func destinationsAreSaidPlainly() {
        let say = RoutingWords.destination
        #expect(say([], 2) == "Not connected")
        #expect(say([link(0, 0), link(1, 1)], 2) == "Channels 1–2")
        #expect(say([link(0, 2), link(1, 3)], 2) == "Channels 3–4")
        #expect(say([link(0, 1), link(1, 0)], 2) == "Custom")
        #expect(say([link(1, 3)], 2) == "Channel 4")
        #expect(say([link(0, 0), link(1, 0)], 2) == "Channel 1")
        #expect(say([link(0, 0), link(0, 1)], 1) == "Channels 1 & 2")
        #expect(say(Set((0..<8).map { link($0, $0) }), 8) == "Channels 1–8")
    }

    /// Whatever the list offers, it says by a name of its own.
    @Test(arguments: [1, 2, 8], [1, 2, 3, 4, 16, 64])
    func everyChoiceHasANameAndFits(source: Int, device: Int) {
        let choices = RoutingWords.destinations(sourceChannels: source, deviceChannels: device)
        let names = choices.map { RoutingWords.destination($0, sourceChannels: source) }
        #expect(!choices.isEmpty)
        #expect(Set(names).count == names.count)
        #expect(!names.contains("Custom") && !names.contains("Not connected"))
        #expect(choices.allSatisfy { $0.allSatisfy { $0.to < device && $0.from < source } })
    }

    @Test func aNewDeviceGetsAFreeName() {
        #expect(RoutingWords.newName(among: []) == "New Device")
        #expect(RoutingWords.newName(among: ["New Device", "New Device 3"]) == "New Device 2")
    }

    /// The numbers of the approved drawing.
    @Test func cablesMeetTheirPorts() {
        let layout = CableLayout(sourceChannels: [1, 1, 2], deviceChannels: 4)
        #expect(layout.tops == [0, 76, 152])
        #expect(layout.heights == [64, 64, 64])
        #expect(layout.sourcePort(0, channel: 0) == 32)
        #expect(layout.sourcePort(2, channel: 1) == 200)
        #expect(layout.devicePort(0) == 63)
        #expect(layout.height == 216)
        // Ports of an interface with many inputs do not lie on each other.
        let many = CableLayout(sourceChannels: [16, 1], deviceChannels: 2)
        #expect(many.sourcePort(0, channel: 1) - many.sourcePort(0, channel: 0) > CableLayout.port)
        #expect(many.tops[1] > many.heights[0])
        #expect(CableLayout(sourceChannels: [], deviceChannels: 2).height == 122)
    }
}

@Suite struct RoutingNoticeTests {
    private let device = VirtualDevice(id: "a", name: "Mix", sources: [
        RoutingSource(kind: .input, reference: "mic", name: "Mic", channels: 1, links: [RouteLink(from: 0, to: 0)]),
    ])

    private func snapshot(_ edit: (inout EngineSnapshot) -> Void = { _ in }) async -> EngineSnapshot {
        var snapshot = await SampleEngine().backend.current()
        edit(&snapshot)
        return snapshot
    }

    @Test func saysOneThingAtATimeTheFirstToSettle() async {
        func notice(_ edit: (inout EngineSnapshot) -> Void) async -> RoutingNotice? {
            RoutingNotice.choose(for: await snapshot(edit), device: device)
        }
        #expect(await notice { _ in } == nil)
        #expect(await notice { $0.driver = .missing; $0.microphonePermission = .denied } == .installDriver)
        #expect(await notice { $0.driver = .notLoaded } == .restartForDriver)
        #expect(await notice { $0.driver = .outdated } == .updateDriver)
        #expect(await notice { $0.microphonePermission = .denied } == .allowMicrophone)
        #expect(await notice { $0.routingStopped = [MeterBoard.key(source: "input:mic", into: "dev.wavelane.virtual.a")] } == .stopped)
        #expect(await notice { $0.routingStopped = [MeterBoard.key(source: "input:mic", into: "another")] } == nil)
        // Before the engine has looked, nothing is claimed.
        #expect(await notice { $0.devices = []; $0.driver = .missing } == nil)
    }

    @Test func anEmptyOrSleepingDeviceAsksForNothing() async {
        let denied = await snapshot { $0.microphonePermission = .denied }
        #expect(RoutingNotice.choose(for: denied, device: VirtualDevice(id: "b", name: "Empty")) == nil)
        var off = device
        off.isOn = false
        #expect(RoutingNotice.choose(for: denied, device: off) == nil)
    }

    @Test func theDriverComesInsideTheAppAndIsInstalledFromThere() throws {
        let driver = try #require(DriverSetup.driverInApp)
        #expect(FileManager.default.isExecutableFile(atPath: driver.appending(path: "Contents/MacOS/WavelaneAudio").path))
        let install = try #require(DriverSetup.install.script)
        #expect(install.contains(driver.path))
        #expect(install.hasSuffix("with administrator privileges"))
        #expect(DriverSetup.remove.script?.contains("/Library/Audio/Plug-Ins/HAL/WavelaneAudio.driver") == true)
    }

    @Test func onlyADriverSignedLikeTheAppItselfIsInstalled() throws {
        let requirement = try #require(DriverSetup.requirement)
        #expect(requirement.contains("identifier \"dev.wavelane.driver\""))
        #expect(requirement.contains("certificate leaf[subject.OU] = "))

        // The driver inside this very app passes; the app itself, which is
        // signed by the same people but is not the driver, does not.
        func passes(_ bundle: URL) throws -> Bool {
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            check.arguments = ["--verify", "--strict", "-R", "=" + requirement, bundle.path]
            check.standardError = FileHandle.nullDevice
            try check.run()
            check.waitUntilExit()
            return check.terminationStatus == 0
        }
        #expect(try passes(try #require(DriverSetup.driverInApp)))
        #expect(try !passes(Bundle.main.bundleURL))
    }
}

@MainActor @Suite struct RoutingModelTests {
    private func ready() async -> RoutingModel {
        let mixer = MixerModel(backend: SampleEngine().backend)
        for _ in 0..<200 where mixer.snapshot.virtualDevices.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        return RoutingModel(mixer: mixer)
    }

    /// Waits until the engine has answered everything sent so far.
    private func answered(_ routing: RoutingModel) async -> [VirtualDevice] {
        await withCheckedContinuation { done in
            routing.mixer.send(.lookAtRouting) { done.resume(returning: $0.virtualDevices) }
        }
    }

    @Test func aChangeShowsAtOnceAndReachesTheEngine() async {
        let routing = await ready()
        routing.change("stream") { $0.isOpen = true }
        #expect(routing.selected?.isOpen == true)
        #expect(await answered(routing) == routing.devices)
    }

    /// A slider's last held-back state must not undo what came after it.
    @Test func whatASliderHeldBackNeverUndoesALaterChange() async {
        let routing = await ready()
        routing.dragging(true, of: "stream")
        for step in 0..<20 { routing.dragSource("app:com.apple.Music", of: "stream", to: Double(step) / 20) }
        routing.removeMonitor("max", of: "stream")
        routing.dragging(false, of: "stream")
        try? await Task.sleep(for: .milliseconds(80))
        let device = await answered(routing).first { $0.id == "stream" }
        #expect(device?.monitors.isEmpty == true)
        #expect(device?.sources.first?.volume == 0.95)
        #expect(routing.devices.first == device)
    }

    @Test func twoClicksConnectAndTheSameTwoPart() async {
        let routing = await ready()
        let source = RoutePort.source(id: "app:com.apple.Music", channel: 0), channel = RoutePort.device(channel: 1)
        let before = routing.selected?.sources[0].links
        routing.click(source, in: "stream")
        #expect(routing.armed == source)
        routing.click(channel, in: "stream")
        #expect(routing.armed == nil)
        #expect(routing.selected?.sources[0].links == before?.union([RouteLink(from: 0, to: 1)]))
        routing.click(channel, in: "stream")
        routing.click(source, in: "stream")
        #expect(routing.selected?.sources[0].links == before)
        // Another port on the same side is picked up instead, and the same
        // one is put down.
        routing.click(channel, in: "stream")
        routing.click(.device(channel: 0), in: "stream")
        #expect(routing.armed == .device(channel: 0))
        routing.click(.device(channel: 0), in: "stream")
        #expect(routing.armed == nil)
    }

    @Test func devicesComeAndGo() async {
        let routing = await ready()
        routing.addDevice()
        #expect(routing.selected?.name == "New Device")
        #expect(routing.selected?.isOpen == false)
        let id = routing.selected?.id ?? ""
        routing.removeDevice(id)
        #expect(routing.selected?.id == "recorder")
        #expect(await answered(routing).map(\.id) == ["stream", "podcast", "recorder"])
        for _ in 0..<30 { routing.addDevice() }
        #expect(routing.devices.count == VirtualDevice.limit)
        #expect(!routing.canAddDevice)
    }

    @Test func sourcesAndListenersAreAddedOnceWithTheDrawingsDefaults() async throws {
        let routing = await ready()
        let podcast = try #require(routing.devices.first { $0.id == "podcast" })
        for _ in 0..<2 { routing.addApp("com.apple.TV", name: "TV", to: podcast) }
        let dell = try #require(routing.outputs.first { $0.uid == "dell" })
        for _ in 0..<2 { routing.addMonitor(dell, to: "podcast") }
        let device = try #require(routing.devices.first { $0.id == "podcast" })
        #expect(device.sources.count == 4)
        #expect(RoutingWords.destination(device.sources[3].links, sourceChannels: 2) == "Channels 1–2")
        #expect(device.monitors.last?.volume == 0.8)
        #expect(device.monitors.count == 2)
    }

    @Test func ourOwnDevicesAreNotOffered() async {
        let routing = await ready()
        #expect(routing.mixer.snapshot.devices.contains { $0.isOurs })
        #expect(!routing.inputs.contains { $0.isOurs })
        #expect(!routing.outputs.contains { $0.isOurs })
    }

    /// macOS will not play the whole Mac into a device that is closed.
    @Test func onlyAnOpenDeviceCanBeTheMacsOutput() async {
        let routing = await ready()
        let mixer = routing.mixer
        func offered() -> Bool { mixer.systemOutputs(keeping: "dell").contains { $0.name == "Stream Mix" } }
        #expect(!offered())
        #expect(mixer.outputDevices(keeping: nil).contains { $0.name == "Stream Mix" })
        routing.change("stream") { $0.isOpen = true }
        for _ in 0..<200 where !offered() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(offered())
    }

    @Test func saysWhenASourceIsHeardTwice() async throws {
        let routing = await ready()
        let stream = try #require(routing.devices.first)
        // In the sample Music plays on the AirPods, where the device is heard.
        #expect(routing.heardTwice(on: stream.monitors[0], of: stream) == ["Music"])
        var elsewhere = stream.monitors[0]
        elsewhere.deviceUID = "speakers"
        #expect(routing.heardTwice(on: elsewhere, of: stream).isEmpty)
    }

    @Test func theEditorIsRemembered() async {
        let name = "routing-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let mixer = MixerModel(backend: SampleEngine().backend)
        RoutingModel(mixer: mixer, defaults: defaults).editor = .matrix
        #expect(RoutingModel(mixer: mixer, defaults: defaults).editor == .matrix)
        #expect(RoutingModel(mixer: mixer).editor == .list)
    }
}
