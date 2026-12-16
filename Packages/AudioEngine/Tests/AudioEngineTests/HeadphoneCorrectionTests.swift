@testable import AudioEngine
import Foundation
import Testing

@Suite struct CorrectionFileTests {
    static let sample = """
    Preamp: -6.1 dB
    Filter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70
    Filter 2: ON PK Fc 2600.5 Hz Gain -3.2 dB Q 1.41
    Filter 3: ON HSC Fc 10000 Hz Gain -2.0 dB Q 0.70
    Filter 4: OFF PK Fc 400 Hz Gain 3.0 dB Q 1.00
    """

    @Test func aFileOfAutoEqIsRead() throws {
        let correction = try CorrectionFile.read(Self.sample, name: "HD 650")
        #expect(correction == HeadphoneCorrection(name: "HD 650", preamp: -6.1, filters: [
            .init(kind: .lowShelf, frequency: 105, gain: 5.5, q: 0.7),
            .init(kind: .peak, frequency: 2600.5, gain: -3.2, q: 1.41),
            .init(kind: .highShelf, frequency: 10_000, gain: -2, q: 0.7),
        ]))
        #expect(abs(20 * log10(correction.response(at: 1_000)) - -6.1) < 1)
    }

    @Test func otherLineEndingsAndDecimalCommasAreRead() throws {
        let text = Self.sample.replacingOccurrences(of: "\n", with: "\r\n").replacingOccurrences(of: ".", with: ",")
        #expect(try CorrectionFile.read(text, name: "a") == CorrectionFile.read(Self.sample, name: "a"))
    }

    @Test(arguments: [
        ("", CorrectionFile.Problem.notACorrection),
        ("Shopping: milk", .notACorrection),
        ("Filter 1: OFF PK Fc 100 Hz Gain 3 dB Q 1", .notACorrection),
        ("GraphicEQ: 20 -1.0; 21 -1.1", .unsupportedFilter),
        ("Filter 1: ON HP Fc 20 Hz", .unsupportedFilter),
        ("Filter 1: ON LS Fc 100 Hz Gain 3 dB", .unsupportedFilter),
        ("Channel: L\nFilter 1: ON PK Fc 100 Hz Gain 3 dB Q 1", .unsupportedFilter),
        ("Filter 1: ON PK Fc 100 Hz Gain 3 dB", .unreadable),
        ("Filter 1: ON PK Fc x Hz Gain 3 dB Q 1", .unreadable),
        ("Filter 1: ON PK Fc 100 Hz Gain 90 dB Q 1", .unreadable),
        ("Preamp: loud\nFilter 1: ON PK Fc 100 Hz Gain 3 dB Q 1", .unreadable),
        ("Filter 1", .unreadable),
    ])
    func whatCannotBeUsedIsRefusedWhole(_ text: String, _ problem: CorrectionFile.Problem) {
        #expect(throws: problem) { try CorrectionFile.read(text, name: "a") }
    }

    @Test func moreThanFitIsRefused() {
        let text = (0...HeadphoneCorrection.filterLimit).map { "Filter \($0): ON PK Fc 100 Hz Gain 1 dB Q 1" }
        #expect(throws: CorrectionFile.Problem.tooManyFilters) {
            try CorrectionFile.read(text.joined(separator: "\n"), name: "a")
        }
    }

    @Test func theModelIsNamedAfterTheFile() {
        #expect(CorrectionFile.name(ofFile: "Sony WH-1000XM5 ParametricEQ.txt") == "Sony WH-1000XM5")
        #expect(CorrectionFile.name(ofFile: "My EQ.txt") == "My EQ")
    }
}

@Suite struct CorrectionEngineTests {
    private static let correction = HeadphoneCorrection(
        name: "HD 650", preamp: -6, filters: [.init(kind: .peak, frequency: 1_000, gain: 4, q: 1)]
    )
    private static let off = HeadphoneCorrection(
        name: "HD 650", preamp: -6, filters: [.init(kind: .peak, frequency: 1_000, gain: 4, q: 1)], isOn: false
    )
    private static func music(_ device: DeviceUID) -> AudioProcess {
        audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: [device])
    }

    private func wants(_ config: Config, output: DeviceUID = "builtin", processes: [AudioProcess] = []) -> [SessionSpec] {
        GraphPlanner.wants(
            config: config,
            snapshot: HALSnapshot(devices: [FakeHAL.builtIn, FakeHAL.dell, FakeHAL.headset], defaultOutput: output, processes: processes),
            ownPID: 1
        )
    }

    @Test func aCorrectedOutputGetsASession() {
        var config = Config()
        config.corrections = ["builtin": Self.correction]
        #expect(wants(config).map(\.correction) == [Self.correction])
        #expect(wants(config).map(\.gain) == [1])
        #expect(wants(config, output: "dell").isEmpty)
        config.corrections = ["builtin": Self.off, "headset": Self.correction]
        #expect(wants(config).isEmpty)
        #expect(wants(config, output: "headset").isEmpty)
    }

    /// An app's strip carries the correction of the output it is heard on.
    @Test func aStripCarriesTheCorrectionOfItsOutput() {
        var config = Config()
        config.corrections = ["dell": Self.correction]
        config.apps = ["com.apple.Music": AppSettings(outputDeviceUID: "dell")]
        #expect(wants(config, processes: [Self.music("builtin")]).map(\.correction) == [Self.correction])
        config.apps = ["com.apple.Music": AppSettings(volume: 0.5)]
        #expect(wants(config, output: "dell", processes: [Self.music("dell")]).map(\.correction) == [Self.correction, Self.correction])
        #expect(wants(config, processes: [Self.music("builtin")]).map(\.correction) == [nil])
    }

    /// Switched off and on it changes the running session, with no gap.
    @Test func itIsSwitchedLiveAndKept() async throws {
        let hal = FakeHAL()
        let builder = FakeSessionBuilder()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: folder), watchdogInterval: nil,
            permissionProbe: { _ in .granted }
        )
        await engine.start()
        await engine.apply(.setCorrection(Self.correction, of: "builtin"))
        await engine.waitForProbe()
        #expect(builder.sessions.count == 1)
        await engine.apply(.setCorrection(Self.off, of: "builtin"))
        #expect(builder.sessions.first?.spec.correction == nil)
        await engine.apply(.setCorrection(Self.correction, of: "builtin"))
        #expect(builder.sessions.count == 1)
        #expect(builder.sessions.first?.stopCount == 0)
        #expect(builder.sessions.first?.spec.correction == Self.correction)
        #expect(await engine.currentSnapshot().corrections == ["builtin": Self.correction])
        #expect(ConfigStore(directory: folder).load().corrections == ["builtin": Self.correction])
        await engine.apply(.setCorrection(nil, of: "builtin"))
        #expect(ConfigStore(directory: folder).load().corrections.isEmpty)
    }

    @Test func aDamagedEntryCostsOnlyItself() throws {
        var config = Config()
        config.corrections = ["a": Self.correction, "b": Self.correction]
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        json["corrections"] = ["a": "nonsense", "b": (json["corrections"] as! [String: Any])["b"]!]
        let read = try JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(read.corrections == ["b": Self.correction])
        // And a file from before there were any.
        json["corrections"] = nil
        #expect(try JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: json)).corrections.isEmpty)
    }
}
