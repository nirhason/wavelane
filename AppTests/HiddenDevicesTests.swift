import AudioEngine
import Foundation
@testable import MenuBarApp
import Testing

@MainActor @Suite struct HiddenDevicesTests {
    @Test func aHiddenDeviceIsNotOfferedUnlessItIsInUse() async throws {
        let model = MixerModel(backend: SampleEngine().backend)
        for _ in 0..<200 where model.snapshot.devices.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.outputDevices(keeping: "dell").map(\.uid).contains("max"))
        model.hiddenDevices.set("max", hidden: true)
        #expect(!model.outputDevices(keeping: "dell").map(\.uid).contains("max"))
        #expect(model.outputDevices(keeping: "max").map(\.uid).contains("max"))
        // Nor among what the volume keys can be put on.
        #expect(!model.snapshot.outputVolumes.contains { $0.deviceUID == "max" })
        // The one in use keeps its volume.
        model.hiddenDevices.set("dell", hidden: true)
        #expect(model.snapshot.outputVolumes.contains { $0.deviceUID == "dell" })
        model.hiddenDevices.set("max", hidden: false)
        #expect(model.snapshot.outputVolumes.contains { $0.deviceUID == "max" })
    }

    @Test func whatIsHiddenStaysHiddenAfterAnotherLaunch() throws {
        let suite = "HiddenDevicesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        HiddenDevices(defaults: defaults).set("tv", hidden: true)
        let later = HiddenDevices(defaults: defaults)
        #expect(later.contains("tv"))
        later.set("tv", hidden: false)
        #expect(HiddenDevices(defaults: defaults).uids.isEmpty)
    }
}
