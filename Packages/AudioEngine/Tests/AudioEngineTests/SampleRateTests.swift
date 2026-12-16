@testable import AudioEngine
import Foundation
import Testing

@Suite struct SampleRateTests {
    @Test func aRangeOfOneValueIsThatValue() {
        #expect(SampleRates.offered(in: [48_000...48_000, 44_100...44_100, 48_000...48_000]) == [44_100, 48_000])
    }

    @Test func aWideRangeOffersTheUsualRatesInIt() {
        #expect(SampleRates.offered(in: [40_000...100_000]) == [44_100, 48_000, 88_200, 96_000])
        #expect(SampleRates.offered(in: [0...0]).isEmpty)
        #expect(SampleRates.offered(in: []).isEmpty)
    }

    @Test func ratesReadAsPeopleWriteThem() {
        #expect(SampleRates.text(44_100) == "44.1 kHz")
        #expect(SampleRates.text(48_000) == "48 kHz")
        #expect(SampleRates.text(192_000) == "192 kHz")
    }

    private func start(_ hal: FakeHAL, _ builder: FakeSessionBuilder) async -> Engine {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: folder), watchdogInterval: nil,
            permissionProbe: { _ in .granted }
        )
        await engine.start()
        return engine
    }

    /// The new session is running before the old one goes.
    @Test func aNewRateGivesTheOutputANewSession() async {
        let hal = FakeHAL(defaultOutput: "dell")
        hal.simulateDevices([FakeHAL.builtIn, FakeHAL.dell.at(48_000, offering: [44_100, 48_000])])
        let builder = FakeSessionBuilder()
        let engine = await start(hal, builder)
        await engine.apply(.setOutputLevel(0.5))
        await engine.waitForProbe()
        #expect(builder.sessions.map(\.spec.sampleRate) == [48_000])

        await engine.apply(.setSampleRate(44_100, of: "dell"))
        #expect(hal.rateCalls == [.init(rate: 44_100, uid: "dell")])
        #expect(builder.sessions.map(\.spec.sampleRate) == [48_000, 44_100])
        #expect(builder.sessions.first?.stopCount == 1)
        #expect(builder.events.all.map { $0.prefix(5) } == ["start", "start", "stop "])
    }

    @Test func aRateTheDeviceDoesNotOfferIsRefused() async {
        let hal = FakeHAL(defaultOutput: "dell")
        hal.simulateDevices([FakeHAL.dell.at(48_000, offering: [44_100, 48_000])])
        let engine = await start(hal, FakeSessionBuilder())
        await engine.apply(.setSampleRate(96_000, of: "dell"))
        await engine.apply(.setSampleRate(48_000, of: "dell"))
        await engine.apply(.setSampleRate(44_100, of: "gone"))
        #expect(hal.rateCalls.isEmpty)
    }
}
