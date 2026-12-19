// Development builds only: this starts audio capture from a command-line
// flag, which a shipped app must never offer.
#if DEBUG
import AVFoundation
import CoreAudio
import Foundation

/// What one measurement on the real audio system found.
public struct LabReport: Codable, Sendable {
    public var scenario: String
    public var numbers: [String: Double] = [:]
    /// Readings over time, one every 25 ms.
    public var series: [String: [Double]] = [:]
    public var notes: [String] = []
    public var error: String?
}

/// Measurements of the per-app sessions on the real audio system, against a
/// test tone played by another process (`Tools/ToneGen`) to a named output.
/// Run on an output nobody listens to and nothing is heard.
///
/// Every measurement reads the audio digitally, through taps of its own:
/// "all" is everything on the output except this app, "ours" is everything
/// except the tone, which leaves only what this app rendered.
public enum AudioLab {
    public static func run(scenario: String, tonePID: pid_t, deviceUID: DeviceUID) async -> LabReport {
        var report = LabReport(scenario: scenario)
        do {
            if scenario == "playing" {
                // Read-only: which processes have sound running, and where.
                let processes = try SystemHAL().snapshot().processes
                for process in processes where process.isPlaying {
                    report.notes.append("\(process.name) [\(process.bundleID)] pid \(process.pid) on \(process.outputDevices.sorted()), owner \(process.owner.map { "\($0)" } ?? "none")")
                }
                for group in ProcessGrouper.groups(processes, ownPID: getpid()) where group.isPlaying {
                    report.notes.append("group \(group.name) [\(group.bundleID)] app \(group.isApp) pids \(group.pids)")
                }
                return report
            }
            if scenario == "mic-status" {
                // 0 not asked yet, 1 restricted, 2 refused, 3 allowed.
                report.numbers["microphonePermission"] = Double(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)
                return report
            }
            guard let device = try SystemHAL().snapshot().device(deviceUID) else {
                throw SessionError.deviceNotFound(deviceUID)
            }
            if scenario == "rest" {
                try await rest(device, &report)
                return report
            }
            if scenario.hasPrefix("record:") {
                try await record(device, seconds: Double(scenario.dropFirst("record:".count)) ?? 10, &report)
                return report
            }
            guard let tone = AudioObject.processObject(forPID: tonePID) else { throw SessionError.noProcesses }
            guard let own = AudioObject.processObject(forPID: getpid()) else { throw SessionError.noProcesses }
            let context = Context(device: device, tonePID: tonePID, tone: tone, own: own)
            switch scenario {
            case "meter": try await meter(context, &report)
            case "strip": try await strip(context, &report)
            case "eq": try await equalizer(context, &report)
            case "output-eq": try await outputEqualizer(context, &report)
            case "boost": try await boost(context, &report)
            case "handover": try await handover(context, &report)
            case "engine": try await engine(context, &report)
            case _ where scenario.hasPrefix("redirect:"):
                try await redirect(context, to: String(scenario.dropFirst("redirect:".count)), &report)
            case "probe": try await probe(context, &report)
            case _ where scenario.hasPrefix("mirror:"):
                try await mirror(context, to: String(scenario.dropFirst("mirror:".count)), &report)
            case _ where scenario.hasPrefix("also:"):
                try await alsoOutputs(context, to: String(scenario.dropFirst("also:".count)), &report)
            case _ where scenario.hasPrefix("rate:"):
                try await sampleRate(context, to: Double(scenario.dropFirst("rate:".count)) ?? 0, &report)
            case "correction": try await correction(context, &report)
            case "inputs-look": try inputs(context, &report, .look)
            case "inputs-run": try inputs(context, &report, .run)
            case "inputs-excluded": try inputs(context, &report, .excludedInDescription)
            case "inputs-unused": try inputs(context, &report, .unusedByTheCallback)
            default: report.error = "unknown scenario"
            }
        } catch {
            report.error = "\(error)"
        }
        return report
    }

    private struct Context {
        let device: DeviceInfo
        let tonePID: pid_t
        let tone: AudioObjectID
        let own: AudioObjectID

        func spec(_ kind: SessionSpec.Kind, gain: Float, leavingOut: [Int32] = []) -> SessionSpec {
            SessionSpec(
                kind: kind, deviceUID: device.uid, sampleRate: device.sampleRate, gain: gain,
                appID: kind == .deviceVolume ? nil : "lab.tone",
                processes: kind == .deviceVolume ? leavingOut : [tonePID]
            )
        }

        /// A listen-only reading of the output, leaving out some processes.
        func probe(excluding processes: [AudioObjectID], _ name: String, on other: DeviceInfo? = nil) throws -> TapIO {
            let device = other ?? device
            let tap = CATapDescription(excludingProcesses: processes, deviceUID: device.uid, stream: 0)
            tap.muteBehavior = .unmuted
            let io = try TapIO(
                tap: tap, name: SessionNaming.prefix + "lab-" + name,
                outputDeviceUID: device.uid, sampleRate: device.sampleRate
            )
            io.setGain(0)
            try io.start()
            return io
        }
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    /// The loudest sample since the previous reading.
    private static func peak(_ io: TapIO) -> Double { Double(io.stats().input_peak) }

    // MARK: Letting go of the output in silence (by ear)

    /// Turns the output down to a tenth for 26 s. For the first half audio
    /// runs all the time, as it does now; after that the session rests
    /// whenever a second has passed without sound. `Scripts/rest-by-ear.sh`
    /// plays three tones into each half: if the last three start with a loud
    /// tick that the first three do not have, resting lets sound through.
    private static func rest(_ device: DeviceInfo, _ report: inout LabReport) async throws {
        guard let own = AudioObject.processObject(forPID: getpid()) else { throw SessionError.noProcesses }
        let tap = CATapDescription(excludingProcesses: [own], deviceUID: device.uid, stream: 0)
        tap.muteBehavior = .mutedWhenTapped
        let io = try TapIO(
            tap: tap, name: SessionNaming.prefix + "lab-rest", outputDeviceUID: device.uid, sampleRate: device.sampleRate
        )
        defer { io.stop() }
        io.setGain(0.1)
        try io.start()
        var silentReadings = 0
        var isResting = false
        var rests = 0
        for reading in 0..<260 {
            await pause(0.1)
            let stats = io.stats()
            report.series["callbacks", default: []].append(Double(stats.callbacks))
            report.series["peak", default: []].append(Double(stats.input_peak))
            if stats.input_peak > 0 { isResting = false }
            silentReadings = stats.input_peak > 0 ? 0 : silentReadings + 1
            if reading >= 130, silentReadings >= 10, !isResting {
                try io.rest()
                isResting = true
                rests += 1
            }
        }
        report.numbers["rests"] = Double(rests)
    }

    // MARK: A session that only listens (spike 17)

    private static func meter(_ c: Context, _ report: inout LabReport) async throws {
        let all = try c.probe(excluding: [c.own], "all")
        defer { all.stop() }
        await pause(0.7)
        _ = peak(all)
        await pause(0.5)
        report.numbers["toneBefore"] = peak(all)

        let began = Date()
        let session = try await SystemSessionBuilder().makeSession(c.spec(.meter, gain: 0))
        report.numbers["secondsToStart"] = Date().timeIntervalSince(began)
        await pause(0.5)
        _ = session.health()
        _ = session.meter()
        _ = peak(all)
        await pause(2)
        let health = session.health()
        report.numbers["callbacksIn2s"] = Double(health.callbacks)
        report.numbers["captured"] = Double(health.inputPeak)
        report.numbers["meterPeak"] = Double(session.meter().peak)
        report.numbers["toneDuring"] = peak(all)
        await session.stop()
        await pause(0.5)
        _ = peak(all)
        await pause(0.5)
        report.numbers["toneAfter"] = peak(all)
    }

    // MARK: An app's strip

    private static func strip(_ c: Context, _ report: inout LabReport) async throws {
        let ours = try c.probe(excluding: [c.tone], "ours")
        defer { ours.stop() }
        let all = try c.probe(excluding: [c.own], "all")
        defer { all.stop() }
        await pause(1)
        _ = peak(all)
        await pause(0.5)
        report.numbers["toneBefore"] = peak(all)
        report.numbers["oursBefore"] = peak(ours)

        let began = Date()
        let session = try await SystemSessionBuilder().makeSession(c.spec(.app, gain: 0.5))
        report.numbers["secondsToStart"] = Date().timeIntervalSince(began)
        await pause(0.7)
        _ = session.health()
        _ = session.meter()
        _ = peak(ours)
        _ = peak(all)
        await pause(2)
        let health = session.health()
        report.numbers["callbacksIn2s"] = Double(health.callbacks)
        report.numbers["captured"] = Double(health.inputPeak)
        report.numbers["renderedAtHalf"] = peak(ours)
        report.numbers["meterOutput"] = Double(session.meter().peak)
        // Muted by the tap: the app itself must no longer reach the output.
        report.numbers["toneWhileStripped"] = peak(all)

        session.setGain(0.25)
        await pause(0.7)
        _ = peak(ours)
        await pause(1)
        report.numbers["renderedAtQuarter"] = peak(ours)

        await session.stop()
        await pause(0.7)
        _ = peak(all)
        _ = peak(ours)
        await pause(0.7)
        report.numbers["toneAfter"] = peak(all)
        report.numbers["oursAfter"] = peak(ours)
    }

    // MARK: The equaliser

    /// A strip at full volume, with one band raised and then lowered around
    /// the test tone's pitch. What comes out is compared with what the
    /// filter's formula says it should be at 440 Hz.
    private static func equalizer(_ c: Context, _ report: inout LabReport) async throws {
        let ours = try c.probe(excluding: [c.tone], "ours")
        defer { ours.stop() }
        let session = try await SystemSessionBuilder().makeSession(c.spec(.app, gain: 1))
        func settled() async -> Double {
            await pause(0.7)
            _ = peak(ours)
            await pause(1)
            return peak(ours)
        }
        let flat = await settled()
        report.numbers["flat"] = flat
        // The 500 Hz band is the one nearest the tone.
        for (name, gain) in [("raised", Float(6)), ("lowered", Float(-12))] {
            var bands = [Float](repeating: 0, count: Tone.bandCount)
            bands[4] = gain
            let tone = Tone(equalizerOn: true, bands: bands)
            session.setTone(tone)
            let measured = await settled()
            report.numbers[name] = measured
            report.numbers["\(name)Ratio"] = flat > 0 ? measured / flat : 0
            report.numbers["\(name)Expected"] = Double(tone.response(at: 440, sampleRate: c.device.sampleRate))
        }
        // Switched off, the strip is as it was.
        session.setTone(Tone())
        report.numbers["flatAgain"] = await settled()
        // Balance cannot be told apart in a reading that is the louder of
        // the two sides; all the way to one side must at least leave the
        // level where it was.
        session.setTone(Tone(balance: 1))
        report.numbers["balancedRight"] = await settled()
        report.numbers["nanGuard"] = Double(session.health().nanGuardHits)
        await session.stop()
    }

    /// The output's own equaliser: first in the output's own session, at
    /// full gain, as on an output with a volume of its own; then in an
    /// app's strip, after the app's own equaliser.
    private static func outputEqualizer(_ c: Context, _ report: inout LabReport) async throws {
        let ours = try c.probe(excluding: [c.tone], "ours")
        defer { ours.stop() }
        func settled() async -> Double {
            await pause(0.7)
            _ = peak(ours)
            await pause(1)
            return peak(ours)
        }
        var bands = [Float](repeating: 0, count: Tone.bandCount)
        bands[4] = 6      // the 500 Hz band is the one nearest the tone
        let raised = Tone(equalizerOn: true, bands: bands)
        let expected = Double(raised.response(at: 440, sampleRate: c.device.sampleRate))

        let output = try await SystemSessionBuilder().makeSession(c.spec(.deviceVolume, gain: 1))
        let flat = await settled()
        report.numbers["output.flat"] = flat
        output.setOutputTone(raised)
        let alone = await settled()
        report.numbers["output.raisedRatio"] = flat > 0 ? alone / flat : 0
        report.numbers["output.raisedExpected"] = expected
        output.setOutputTone(Tone(balance: 1))
        report.numbers["output.balancedRight"] = await settled()
        output.setOutputTone(Tone())
        report.numbers["output.flatAgain"] = await settled()
        report.numbers["output.nanGuard"] = Double(output.health().nanGuardHits)
        report.numbers["output.gaps"] = Double(output.health().gaps)
        await output.stop()

        // An app's strip carries both: its own, then its output's.
        let strip = try await SystemSessionBuilder().makeSession(c.spec(.app, gain: 1))
        let plain = await settled()
        report.numbers["strip.flat"] = plain
        strip.setTone(raised)
        strip.setOutputTone(raised)
        let both = await settled()
        report.numbers["strip.bothRatio"] = plain > 0 ? both / plain : 0
        report.numbers["strip.bothExpected"] = expected * expected
        strip.setTone(Tone())
        let outputOnly = await settled()
        report.numbers["strip.outputOnlyRatio"] = plain > 0 ? outputOnly / plain : 0
        report.numbers["strip.gaps"] = Double(strip.health().gaps)
        await strip.stop()
    }

    // MARK: Boost and the limiter

    private static func boost(_ c: Context, _ report: inout LabReport) async throws {
        // This one is loud by design (a boost run into the limiter), so the
        // output's own volume is turned to nothing for its length and put
        // back afterwards. The readings are taken before that volume.
        let saved = silenceHardware(c.device.uid)
        for (element, level) in saved { report.numbers["hardwareVolumeBefore.\(element)"] = Double(level) }
        defer {
            restoreHardware(c.device.uid, saved)
            for (element, level) in silenceHardware(c.device.uid, readOnly: true) {
                report.numbers["hardwareVolumeAfter.\(element)"] = Double(level)
            }
        }
        let ours = try c.probe(excluding: [c.tone], "ours")
        defer { ours.stop() }
        let session = try await SystemSessionBuilder().makeSession(c.spec(.app, gain: 1))
        await pause(0.8)
        _ = session.health()
        _ = peak(ours)
        await pause(1)
        report.numbers["captured"] = Double(session.health().inputPeak)
        report.numbers["renderedAt100"] = peak(ours)
        for (name, volume) in [("200", Float(2)), ("300", 3), ("400", 4)] {
            session.setGain(BoostMapping.gain(forVolume: volume))
            await pause(0.8)
            _ = session.health()
            _ = peak(ours)
            await pause(1.2)
            let health = session.health()
            report.numbers["renderedAt\(name)"] = peak(ours)
            report.numbers["limiterAt\(name)"] = Double(health.limiterReduction)
            report.numbers["gainAt\(name)"] = Double(BoostMapping.gain(forVolume: volume))
        }
        await session.stop()
    }

    private static func silenceHardware(_ uid: DeviceUID, readOnly: Bool = false) -> [AudioObjectPropertyElement: Float32] {
        guard let device = AudioObject.device(forUID: uid) else { return [:] }
        var saved: [AudioObjectPropertyElement: Float32] = [:]
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            let address = AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: element)
            guard AudioObject.has(device, address), AudioObject.isSettable(device, address),
                  let level = try? AudioObject.get(device, address, default: Float32(-1)), level >= 0 else { continue }
            saved[element] = level
            if !readOnly { try? AudioObject.set(device, address, Float32(0)) }
        }
        return saved
    }

    private static func restoreHardware(_ uid: DeviceUID, _ saved: [AudioObjectPropertyElement: Float32]) {
        guard let device = AudioObject.device(forUID: uid) else { return }
        for (element, level) in saved {
            let address = AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: element)
            try? AudioObject.set(device, address, level)
        }
    }

    // MARK: Handing an app between its strip and the output's session (spike 18)

    private static func handover(_ c: Context, _ report: inout LabReport) async throws {
        let ours = try c.probe(excluding: [c.tone], "ours")
        defer { ours.stop() }
        let all = try c.probe(excluding: [c.own], "all")
        defer { all.stop() }
        let reconciler = Reconciler(builder: SystemSessionBuilder(), now: { ContinuousClock.now })
        let sampler = Sampler(ours: ours, all: all)
        sampler.start()

        func phase(_ name: String, _ specs: [SessionSpec], seconds: Double) async {
            sampler.mark(name)
            let failures = await reconciler.reconcile(specs)
            if !failures.isEmpty { sampler.note("\(name): \(failures.count) build failure(s)") }
            sampler.mark(name + " done")
            await pause(seconds)
        }
        await pause(1)
        await phase("output alone", [c.spec(.deviceVolume, gain: 0.5)], seconds: 1.5)
        await phase("strip joins", [c.spec(.app, gain: 0.25), c.spec(.deviceVolume, gain: 0.5, leavingOut: [c.tonePID])], seconds: 1.5)
        await phase("strip leaves", [c.spec(.deviceVolume, gain: 0.5)], seconds: 1.5)
        await phase("strip joins again", [c.spec(.app, gain: 0.25), c.spec(.deviceVolume, gain: 0.5, leavingOut: [c.tonePID])], seconds: 1.5)
        await phase("all stop", [], seconds: 1)
        sampler.stop()
        report.series["ours"] = sampler.ours
        report.series["all"] = sampler.all
        report.notes = sampler.notes
    }

    /// Reads both probes every 25 ms.
    private final class Sampler: @unchecked Sendable {
        private let oursIO: TapIO
        private let allIO: TapIO
        private let lock = NSLock()
        private var task: Task<Void, Never>?
        private(set) var ours: [Double] = []
        private(set) var all: [Double] = []
        private(set) var notes: [String] = []

        init(ours: TapIO, all: TapIO) {
            oursIO = ours
            allIO = all
        }

        func start() {
            task = Task.detached { [self] in
                while !Task.isCancelled {
                    let o = Double(oursIO.stats().input_peak), a = Double(allIO.stats().input_peak)
                    lock.withLock {
                        ours.append(o)
                        all.append(a)
                    }
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
        }

        func mark(_ name: String) { lock.withLock { notes.append("\(ours.count): \(name)") } }
        func note(_ text: String) { lock.withLock { notes.append(text) } }
        func stop() { task?.cancel() }
    }

    // MARK: The whole chain, through the real engine

    /// A real engine with settings of its own (a temporary folder, so the
    /// user's are not touched) is told what the panel would tell it, about
    /// whichever app the tone belongs to.
    private static func engine(_ c: Context, _ report: inout LabReport) async throws {
        let ours = try c.probe(excluding: [c.tone], "ours")
        defer { ours.stop() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wavelane-lab-\(UUID().uuidString)")
        let engine = Engine(
            hal: SystemHAL(), sessions: SystemSessionBuilder(), store: ConfigStore(directory: folder),
            permissionProbe: { await CapturePermissionProbe.run(keepOwnOutputAudible: $0) },
            ownsDriver: false
        )
        await engine.start()
        let groups = ProcessGrouper.groups(try SystemHAL().snapshot().processes, ownPID: getpid())
        guard let group = groups.first(where: { $0.pids.contains(c.tonePID) }) else {
            report.error = "the tone's process is in no group"
            return
        }
        let id = group.bundleID
        report.notes.append("the tone belongs to \(group.name) [\(id)], an app: \(group.isApp), processes: \(group.pids.count)")

        func row() async -> AppState? { await engine.currentSnapshot().apps.first { $0.id == id } }
        func settle(_ seconds: Double) async {
            await pause(seconds)
            _ = engine.meters.read()
            _ = peak(ours)
            await pause(0.8)
        }
        func record(_ name: String) async {
            let levels = engine.meters.read()
            report.numbers["\(name).rendered"] = peak(ours)
            report.numbers["\(name).meter"] = levels[id].map { Double($0.peak) } ?? -1
            report.numbers["\(name).limiter"] = levels[id].map { Double($0.limiterReduction) } ?? -1
            if let row = await row() {
                report.notes.append("\(name): volume \(row.volume), muted \(row.muted), status \(row.status), playing \(row.isPlaying), controllable \(row.isControllable), left alone \(row.exclusion.map { "\($0)" } ?? "no")")
            } else {
                report.notes.append("\(name): no row")
            }
        }

        await engine.apply(.setPanelOpen(true))
        await settle(3)
        report.notes.append("permission: \(await engine.currentSnapshot().capturePermission), rows: \(await engine.currentSnapshot().apps.map(\.name))")
        await record("untouched")

        await engine.apply(.setAppVolume(id, 0.5))
        await settle(1.2)
        report.numbers["expectedAt50"] = Double(BoostMapping.gain(forVolume: 0.5)) * (report.numbers["untouched.meter"] ?? 0)
        await record("at50")

        await engine.apply(.setAppVolume(id, 4))
        await settle(1.2)
        await record("at400")

        await engine.apply(.setAppMuted(id, true))
        await settle(1.2)
        await record("muted")

        await engine.apply(.setAppVolume(id, 1))
        await settle(1.5)
        await record("backAt100")

        await engine.apply(.setAppExcluded(id, true))
        await settle(1.2)
        await record("leftAlone")
        await engine.apply(.setAppExcluded(id, false))

        await engine.apply(.setAppVolume(id, 0.25))
        await engine.apply(.setPanelOpen(false))
        await settle(1.2)
        await record("panelClosedAt25")
        report.numbers["expectedAt25"] = Double(BoostMapping.gain(forVolume: 0.25)) * (report.numbers["untouched.meter"] ?? 0)

        // What the settings file holds, then stop everything.
        if let saved = try? String(contentsOf: folder.appendingPathComponent("config.json"), encoding: .utf8) {
            report.notes.append("saved: " + saved.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
        }
        await engine.apply(.systemWillSleep)
        await pause(0.5)
        try? FileManager.default.removeItem(at: folder)
    }

    /// The tone's app is sent to another output through the real engine.
    /// That output's own volume is turned to nothing for the length of the
    /// measurement and put back, so nothing is heard; the readings are
    /// taken before that volume.
    private static func redirect(_ c: Context, to targetUID: DeviceUID, _ report: inout LabReport) async throws {
        guard let target = try SystemHAL().snapshot().device(targetUID), target.supportsAppSessions else {
            report.error = "no usable output \(targetUID)"
            return
        }
        let saved = silenceHardware(target.uid)
        for (element, level) in saved { report.numbers["targetVolumeBefore.\(element)"] = Double(level) }
        guard !saved.isEmpty else {
            report.error = "the target's volume cannot be turned down, so this would be heard"
            return
        }
        defer {
            restoreHardware(target.uid, saved)
            for (element, level) in silenceHardware(target.uid, readOnly: true) {
                report.numbers["targetVolumeAfter.\(element)"] = Double(level)
            }
        }
        let atSource = try c.probe(excluding: [c.tone], "source")
        defer { atSource.stop() }
        let atTarget = try c.probe(excluding: [c.tone], "target", on: target)
        defer { atTarget.stop() }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wavelane-lab-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = Engine(
            hal: SystemHAL(), sessions: SystemSessionBuilder(), store: ConfigStore(directory: folder),
            permissionProbe: { await CapturePermissionProbe.run(keepOwnOutputAudible: $0) },
            ownsDriver: false
        )
        await engine.start()
        let groups = ProcessGrouper.groups(try SystemHAL().snapshot().processes, ownPID: getpid())
        guard let id = groups.first(where: { $0.pids.contains(c.tonePID) })?.bundleID else {
            report.error = "the tone's process is in no group"
            return
        }
        report.notes.append("source \(c.device.name) at \(c.device.sampleRate) Hz, target \(target.name) at \(target.sampleRate) Hz")

        func record(_ name: String) async {
            await pause(1.5)
            _ = peak(atSource)
            _ = peak(atTarget)
            await pause(0.8)
            report.numbers["\(name).renderedAtSource"] = peak(atSource)
            report.numbers["\(name).renderedAtTarget"] = peak(atTarget)
            let row = await engine.currentSnapshot().apps.first { $0.id == id }
            report.notes.append("\(name): status \(row.map { "\($0.status)" } ?? "no row"), output \(row?.outputDeviceUID ?? "its own"), volume \(row?.volume ?? -1)")
        }

        await pause(2)
        await record("untouched")
        await engine.apply(.setAppOutput(id, target.uid))
        await record("sent")
        await engine.apply(.setAppVolume(id, 0.5))
        await record("sentAt50")
        await engine.apply(.setAppOutput(id, nil))
        await record("backAt50")
        await engine.apply(.setAppVolume(id, 1))
        await record("back")
        await engine.apply(.systemWillSleep)
        await pause(0.5)
    }

    /// Listens only: what reaches the output besides the tone (whatever the
    /// app that is running on this Mac re-renders), and the tone itself.
    private static func probe(_ c: Context, _ report: inout LabReport) async throws {
        let ours = try c.probe(excluding: [c.tone, c.own], "others")
        defer { ours.stop() }
        let all = try c.probe(excluding: [c.own], "all")
        defer { all.stop() }
        await pause(1.5)
        _ = peak(ours)
        _ = peak(all)
        await pause(2)
        report.numbers["everythingButTheTone"] = peak(ours)
        report.numbers["everything"] = peak(all)
    }

    // MARK: Several outputs, sample rates, correction and recordings (2026-12-19)

    /// The real audio system as the lab's own engine should see it: the
    /// output in use is the one the tone plays to, and nothing the user
    /// hears is touched. Volumes, default devices and the driver are left alone.
    private struct LabHAL: HALClient {
        let real = SystemHAL()
        let output: DeviceUID

        func snapshot() throws -> HALSnapshot {
            var snapshot = try real.snapshot()
            snapshot.defaultOutput = output
            return snapshot
        }

        func levels(in snapshot: HALSnapshot, outputs: Set<DeviceUID>) -> HALSnapshot {
            var levels = real.levels(in: snapshot, outputs: outputs)
            levels.defaultOutput = output
            return levels
        }

        func setDefaultDevice(_ uid: DeviceUID, role: DeviceRole) throws {}
        func setHardwareLevel(_ level: Float, deviceUID: DeviceUID, scope: VolumeScope) throws {}
        func setHardwareMuted(_ muted: Bool, deviceUID: DeviceUID, scope: VolumeScope) throws {}
        func setSampleRate(_ rate: Double, deviceUID: DeviceUID) throws {
            try real.setSampleRate(rate, deviceUID: deviceUID)
        }
        func publish(_ devices: [PublishedDevice]) throws {}
        func isRunningSomewhere(_ uid: DeviceUID) -> Bool { real.isRunningSomewhere(uid) }
        func events() -> AsyncStream<HALEvent> { real.events() }
    }

    private static func labEngine(on output: DeviceUID, folder: URL) -> Engine {
        Engine(
            hal: LabHAL(output: output), sessions: SystemSessionBuilder(), store: ConfigStore(directory: folder),
            permissionProbe: { await CapturePermissionProbe.run(keepOwnOutputAudible: $0) },
            ownsDriver: false
        )
    }

    private static func toneApp(_ c: Context) throws -> String? {
        ProcessGrouper.groups(try SystemHAL().snapshot().processes, ownPID: getpid())
            .first { $0.pids.contains(c.tonePID) }?.bundleID
    }

    /// Several outputs, session by session: whether a mirror (an unmuted
    /// tap of a whole output) still hears what that output's own muting tap
    /// takes, and whether an app with a strip reaches the other output once,
    /// by its copy. The other output's volume is turned to nothing meanwhile.
    private static func mirror(_ c: Context, to targetUID: DeviceUID, _ report: inout LabReport) async throws {
        guard let target = try SystemHAL().snapshot().device(targetUID), target.supportsAppSessions,
              target.uid != c.device.uid
        else {
            report.error = "no usable output \(targetUID)"
            return
        }
        let saved = silenceHardware(target.uid)
        defer { restoreHardware(target.uid, saved) }
        let savedSource = silenceHardware(c.device.uid)
        defer { restoreHardware(c.device.uid, savedSource) }
        let atSource = try c.probe(excluding: [c.tone], "source")
        defer { atSource.stop() }
        let atTarget = try c.probe(excluding: [c.tone], "target", on: target)
        defer { atTarget.stop() }
        let reconciler = Reconciler(builder: SystemSessionBuilder(), now: { ContinuousClock.now })
        let sampler = Sampler(ours: atSource, all: atTarget)
        sampler.start()
        func mirror(leavingOut: [Int32] = []) -> SessionSpec {
            SessionSpec(
                kind: .mirror, deviceUID: target.uid, sampleRate: target.sampleRate, gain: 1,
                processes: leavingOut, sourceUID: c.device.uid
            )
        }
        let copy = SessionSpec(
            kind: .appCopy, deviceUID: target.uid, sampleRate: target.sampleRate, gain: 0.25,
            appID: "lab.tone", processes: [c.tonePID]
        )
        func phase(_ name: String, _ specs: [SessionSpec], seconds: Double) async {
            sampler.mark(name)
            let failures = await reconciler.reconcile(specs)
            if !failures.isEmpty { sampler.note("\(name): \(failures.count) build failure(s)") }
            await pause(seconds)
        }
        await pause(1)
        await phase("mirror alone", [mirror()], seconds: 2)
        await phase("output at half", [mirror(), c.spec(.deviceVolume, gain: 0.5)], seconds: 2)
        await phase("strip with its copy", [
            copy, c.spec(.app, gain: 0.25), mirror(leavingOut: [c.tonePID]),
            c.spec(.deviceVolume, gain: 0.5, leavingOut: [c.tonePID]),
        ], seconds: 2)
        await phase("strip gone", [mirror(), c.spec(.deviceVolume, gain: 0.5)], seconds: 2)
        await phase("all stop", [], seconds: 1)
        sampler.stop()
        report.series["source"] = sampler.ours
        report.series["target"] = sampler.all
        report.notes = sampler.notes
    }

    /// Several outputs through the real engine, which takes the tone's
    /// output to be the one in use. The other output's volume is turned to
    /// nothing meanwhile, so nothing is heard there.
    private static func alsoOutputs(_ c: Context, to targetUID: DeviceUID, _ report: inout LabReport) async throws {
        guard let target = try SystemHAL().snapshot().device(targetUID), target.supportsAppSessions,
              target.uid != c.device.uid
        else {
            report.error = "no usable output \(targetUID)"
            return
        }
        let saved = silenceHardware(target.uid)
        guard !saved.isEmpty else {
            report.error = "the target's volume cannot be turned down, so this would be heard"
            return
        }
        defer { restoreHardware(target.uid, saved) }
        let savedSource = silenceHardware(c.device.uid)
        defer { restoreHardware(c.device.uid, savedSource) }
        let atSource = try c.probe(excluding: [c.tone], "source")
        defer { atSource.stop() }
        let atTarget = try c.probe(excluding: [c.tone], "target", on: target)
        defer { atTarget.stop() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wavelane-lab-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = labEngine(on: c.device.uid, folder: folder)
        await engine.start()
        guard let id = try toneApp(c) else {
            report.error = "the tone's process is in no group"
            return
        }
        report.notes.append("app \(id); source \(c.device.name) at \(c.device.sampleRate) Hz, target \(target.name) at \(target.sampleRate) Hz")
        let sampler = Sampler(ours: atSource, all: atTarget)
        sampler.start()
        func step(_ name: String, _ commands: [EngineCommand], seconds: Double = 2.5) async {
            sampler.mark(name)
            for command in commands { await engine.apply(command) }
            await pause(seconds)
        }
        await pause(1.5)
        await step("untouched", [])
        await step("also on", [.setAlsoOutputs([target.uid])])
        await step("app at 50", [.setAppVolume(id, 0.5)])
        await step("app muted", [.setAppMuted(id, true)])
        await step("app back", [.setAppMuted(id, false), .setAppVolume(id, 1)], seconds: 4.5)
        await step("also off", [.setAlsoOutputs([])])
        await step("app also on", [.setAppAlsoOutputs(id, [target.uid])])
        await step("app also at 50", [.setAppVolume(id, 0.5)])
        await step("app also off", [.setAppAlsoOutputs(id, []), .setAppVolume(id, 1)], seconds: 4.5)
        sampler.stop()
        report.series["source"] = sampler.ours
        report.series["target"] = sampler.all
        report.notes += sampler.notes
        report.numbers["gainAt50"] = Double(BoostMapping.gain(forVolume: 0.5))
        let snapshot = await engine.currentSnapshot()
        report.notes.append("stopped outputs: \(snapshot.alsoOutputsStopped.count)")
        await engine.apply(.systemWillSleep)
        await pause(0.5)
    }

    /// Another sample rate for the tone's output while an app on it is
    /// turned down, and back: the app's session is made again each time.
    /// The output's own volume is turned to nothing meanwhile.
    private static func sampleRate(_ c: Context, to rate: Double, _ report: inout LabReport) async throws {
        let original = c.device.sampleRate
        guard rate != original, c.device.sampleRates.contains(rate) else {
            report.error = "\(c.device.name) offers \(c.device.sampleRates), and \(rate) is not another of them"
            return
        }
        let saved = silenceHardware(c.device.uid)
        defer { restoreHardware(c.device.uid, saved) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wavelane-lab-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = labEngine(on: c.device.uid, folder: folder)
        await engine.start()
        guard let id = try toneApp(c) else {
            report.error = "the tone's process is in no group"
            return
        }
        func measure(_ name: String) async throws {
            let now = try SystemHAL().snapshot().device(c.device.uid) ?? c.device
            let ours = try c.probe(excluding: [c.tone], name + "-ours", on: now)
            defer { ours.stop() }
            await pause(1)
            _ = peak(ours)
            await pause(1)
            report.numbers["\(name).rendered"] = peak(ours)
            report.numbers["\(name).rate"] = now.sampleRate
            let row = await engine.currentSnapshot().apps.first { $0.id == id }
            report.notes.append("\(name): status \(row.map { "\($0.status)" } ?? "no row"), volume \(row?.volume ?? -1)")
        }
        await pause(1.5)
        await engine.apply(.setAppVolume(id, 0.5))
        await pause(1)
        try await measure("before")
        await engine.apply(.setSampleRate(rate, of: c.device.uid))
        await pause(3)
        try await measure("after")
        await engine.apply(.setSampleRate(original, of: c.device.uid))
        await pause(3)
        try await measure("restored")
        report.numbers["gainAt50"] = Double(BoostMapping.gain(forVolume: 0.5))
        await engine.apply(.setAppVolume(id, 1))
        await engine.apply(.systemWillSleep)
        await pause(0.5)
    }

    /// Headphone correction on the output in use: a preamp alone, then a
    /// filter at the tone's frequency that undoes it, then none.
    private static func correction(_ c: Context, _ report: inout LabReport) async throws {
        let saved = silenceHardware(c.device.uid)
        defer { restoreHardware(c.device.uid, saved) }
        let ours = try c.probe(excluding: [c.tone], "ours")
        defer { ours.stop() }
        let all = try c.probe(excluding: [c.own], "all")
        defer { all.stop() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wavelane-lab-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = labEngine(on: c.device.uid, folder: folder)
        await engine.start()
        let sampler = Sampler(ours: ours, all: all)
        sampler.start()
        func step(_ name: String, _ commands: [EngineCommand], seconds: Double = 2.5) async {
            sampler.mark(name)
            for command in commands { await engine.apply(command) }
            await pause(seconds)
        }
        let uid = c.device.uid
        await pause(1.5)
        await step("untouched", [])
        // A correction always has a filter: one far from the tone leaves the preamp.
        await step("preamp -6 dB", [.setCorrection(HeadphoneCorrection(
            name: "lab", preamp: -6, filters: [.init(kind: .peak, frequency: 8000, gain: 3, q: 2)]
        ), of: uid)])
        await step("and +6 dB at 440 Hz", [.setCorrection(HeadphoneCorrection(
            name: "lab", preamp: -6, filters: [.init(kind: .peak, frequency: 440, gain: 6, q: 2)]
        ), of: uid)])
        await step("off", [.setCorrection(nil, of: uid)], seconds: 4.5)
        sampler.stop()
        report.series["ours"] = sampler.ours
        report.series["all"] = sampler.all
        report.notes = sampler.notes
        await engine.apply(.systemWillSleep)
        await pause(0.5)
    }

    /// What a recording app gets from a device's input, read on the
    /// device's own clock. Only numbers are kept: how loud, how often the
    /// wave crosses zero, and how often it breaks (a jump no tone of that
    /// level makes) or stops.
    private final class InputReading: @unchecked Sendable {
        let rate: Double
        var callbacks = 0
        var frames = 0
        var peak: Float = 0
        var peakOfSecond: Float = 0
        var squares = 0.0
        var crossings = 0
        var breaks = 0
        var zeroRun = 0
        var longestZeroRun = 0
        var dropouts = 0
        var previous: Float = 0
        var beforePrevious: Float = 0
        var framesThisSecond = 0
        var peakThisSecond: Float = 0
        var breaksThisSecond = 0
        var peaks: [Float] = []
        var breaksBySecond: [Int] = []

        init(rate: Double, seconds: Double) {
            self.rate = rate
            peaks.reserveCapacity(Int(seconds) + 16)
            breaksBySecond.reserveCapacity(Int(seconds) + 16)
        }

        func take(_ value: Float, _ other: Float) {
            frames += 1
            let size = abs(value)
            peak = max(peak, size)
            peakOfSecond = max(peakOfSecond, abs(other))
            peakThisSecond = max(peakThisSecond, size)
            squares += Double(value * value)
            if previous < 0, value >= 0 { crossings += 1 }
            if frames > Int(rate / 2), abs(value - 2 * previous + beforePrevious) > max(0.1 * peak, 0.0001) {
                breaks += 1
                breaksThisSecond += 1
            }
            if value == 0 {
                zeroRun += 1
            } else {
                if zeroRun >= Int(rate / 1000) { dropouts += 1 }
                longestZeroRun = max(longestZeroRun, zeroRun)
                zeroRun = 0
            }
            beforePrevious = previous
            previous = value
            framesThisSecond += 1
            if framesThisSecond >= Int(rate) {
                if peaks.count < peaks.capacity {
                    peaks.append(peakThisSecond)
                    breaksBySecond.append(breaksThisSecond)
                }
                framesThisSecond = 0
                peakThisSecond = 0
                breaksThisSecond = 0
            }
        }
    }

    private static func record(_ device: DeviceInfo, seconds: Double, _ report: inout LabReport) async throws {
        report.numbers["microphonePermission"] = Double(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)
        guard let id = AudioObject.device(forUID: device.uid) else { throw SessionError.deviceNotFound(device.uid) }
        let reading = InputReading(rate: device.sampleRate, seconds: seconds)
        var proc: AudioDeviceIOProcID?
        let made = AudioDeviceCreateIOProcIDWithBlock(&proc, id, nil) { _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = buffers.first, let data = first.mData else { return }
            reading.callbacks += 1
            let channels = Int(max(1, first.mNumberChannels))
            let frames = Int(first.mDataByteSize) / (4 * channels)
            let values = data.assumingMemoryBound(to: Float.self)
            let second = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            for frame in 0..<frames {
                reading.take(values[frame * channels], channels > 1 ? values[frame * channels + 1] : second?[frame] ?? 0)
            }
        }
        guard made == noErr, let proc else { throw SessionError.hal(HALError(operation: "make a reading", status: made)) }
        let started = AudioDeviceStart(id, proc)
        guard started == noErr else {
            AudioDeviceDestroyIOProcID(id, proc)
            throw SessionError.hal(HALError(operation: "start a reading", status: started))
        }
        await pause(seconds)
        AudioDeviceStop(id, proc)
        AudioDeviceDestroyIOProcID(id, proc)
        await pause(0.1)
        let frames = Double(max(1, reading.frames))
        report.numbers["callbacks"] = Double(reading.callbacks)
        report.numbers["seconds"] = Double(reading.frames) / reading.rate
        report.numbers["peak"] = Double(reading.peak)
        report.numbers["peakOfChannelTwo"] = Double(reading.peakOfSecond)
        report.numbers["rms"] = (reading.squares / frames).squareRoot()
        report.numbers["frequency"] = Double(reading.crossings) * reading.rate / frames
        report.numbers["breaks"] = Double(reading.breaks)
        report.numbers["dropouts"] = Double(reading.dropouts)
        report.numbers["longestSilenceMs"] = Double(max(reading.longestZeroRun, reading.zeroRun)) * 1000 / reading.rate
        report.series["peakBySecond"] = reading.peaks.map(Double.init)
        report.series["breaksBySecond"] = reading.breaksBySecond.map(Double.init)
    }

    // MARK: An output that has inputs of its own (spike 14)

    enum InputsMode {
        /// Build the aggregate and describe its streams; start nothing.
        case look
        /// The shape a strip has today, started.
        case run
        /// The output device joins with its inputs declared as none.
        case excludedInDescription
        /// Everything joins, but the callback asks for the tap's stream only.
        case unusedByTheCallback
    }

    /// Builds the shape of a strip on the device and reports what the audio
    /// callback is handed: how many input buffers, how many channels each,
    /// and which of them carries the tapped tone. The tap is muted, so a
    /// device that loops its output back to its input stays silent there and
    /// only the tap's buffer can hold the tone.
    private static func inputs(_ c: Context, _ report: inout LabReport, _ mode: InputsMode) throws {
        let found = try layout(c, mode)
        report.notes = found.notes
        for (index, value) in found.peaks.enumerated() { report.numbers["buffer\(index).peak"] = value }
        for (index, value) in found.channels.enumerated() { report.numbers["buffer\(index).channels"] = Double(value) }
        for (index, value) in found.hasData.enumerated() { report.numbers["buffer\(index).hasData"] = value ? 1 : 0 }
        report.numbers["outputBuffers"] = Double(found.outputBuffers)
        report.numbers["microphonePermission"] = Double(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)
    }

    private struct Layout {
        var notes: [String] = []
        var peaks: [Double] = []
        var channels: [Int] = []
        var hasData: [Bool] = []
        var outputBuffers = 0
    }

    private final class Recorder: @unchecked Sendable {
        let lock = NSLock()
        var peaks: [Float] = []
        var channels: [Int] = []
        var hasData: [Bool] = []
        var outputBuffers = 0
        var calls = 0
    }

    private static func layout(_ c: Context, _ mode: InputsMode) throws -> Layout {
        var result = Layout()
        let tap = CATapDescription(stereoMixdownOfProcesses: [c.tone])
        tap.muteBehavior = .mutedWhenTapped
        tap.name = SessionNaming.prefix + "lab-inputs"
        tap.uuid = UUID()
        tap.isPrivate = true
        var tapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(tap, &tapID)
        guard status == noErr else { throw SessionError.hal(HALError(operation: "create tap", status: status)) }
        defer { AudioHardwareDestroyProcessTap(tapID) }

        var description = TapIO.aggregateDescription(
            uid: "sc.lab-inputs.\(UUID().uuidString)", name: SessionNaming.prefix + "lab-inputs",
            outputDeviceUID: c.device.uid, tapUUID: tap.uuid
        )
        if mode == .excludedInDescription {
            description[kAudioAggregateDeviceSubDeviceListKey] = [[
                kAudioSubDeviceUIDKey: c.device.uid,
                kAudioSubDeviceInputChannelsKey: 0,
                kAudioSubDeviceOutputChannelsKey: c.device.outputChannels,
            ]]
        }
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate)
        guard status == noErr else { throw SessionError.hal(HALError(operation: "create aggregate", status: status)) }
        defer { AudioHardwareDestroyAggregateDevice(aggregate) }

        // What the aggregate says about its input streams, in order.
        let streams = (try? AudioObject.getArray(
            aggregate, AudioObject.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput),
            of: AudioObjectID.self
        )) ?? []
        for (index, stream) in streams.enumerated() {
            let format = (try? AudioObject.get(
                stream, AudioObject.address(kAudioStreamPropertyVirtualFormat), default: AudioStreamBasicDescription()
            )) ?? AudioStreamBasicDescription()
            let terminal = (try? AudioObject.get(stream, AudioObject.address(kAudioStreamPropertyTerminalType), default: UInt32(0))) ?? 0
            let start = (try? AudioObject.get(stream, AudioObject.address(kAudioStreamPropertyStartingChannel), default: UInt32(0))) ?? 0
            result.notes.append("input stream \(index): \(format.mChannelsPerFrame) ch, starts at channel \(start), terminal type \(fourCC(terminal))")
        }
        result.notes.append("input channels in all: \(AudioObject.channelCount(aggregate, scope: kAudioObjectPropertyScopeInput))")
        if mode == .look { return result }

        let recorder = Recorder()
        var procID: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, nil) { _, input, _, output, _ in
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            recorder.lock.lock()
            if recorder.peaks.count != inputs.count {
                recorder.peaks = Array(repeating: 0, count: inputs.count)
                recorder.channels = Array(repeating: 0, count: inputs.count)
                recorder.hasData = Array(repeating: false, count: inputs.count)
            }
            for (index, buffer) in inputs.enumerated() {
                recorder.channels[index] = Int(buffer.mNumberChannels)
                guard let data = buffer.mData else { continue }
                recorder.hasData[index] = true
                let samples = UnsafeBufferPointer(
                    start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                )
                for sample in samples where abs(sample) > recorder.peaks[index] { recorder.peaks[index] = abs(sample) }
            }
            let outputs = UnsafeMutableAudioBufferListPointer(output)
            recorder.outputBuffers = outputs.count
            for buffer in outputs { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
            recorder.calls += 1
            recorder.lock.unlock()
        }
        guard status == noErr, let procID else { throw SessionError.hal(HALError(operation: "create IOProc", status: status)) }
        defer { AudioDeviceDestroyIOProcID(aggregate, procID) }

        if mode == .unusedByTheCallback, !streams.isEmpty {
            // Ask for the last input stream alone: the tap comes after the
            // device's own inputs if the first run said so. Recorded either way.
            let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + MemoryLayout<UInt32>.size * (streams.count - 1)
            let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
            defer { raw.deallocate() }
            raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
            let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
            usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
            usage.pointee.mNumberStreams = UInt32(streams.count)
            let flags = UnsafeMutableBufferPointer(
                start: raw.advanced(by: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!)
                    .assumingMemoryBound(to: UInt32.self),
                count: streams.count
            )
            for index in 0..<streams.count { flags[index] = index == streams.count - 1 ? 1 : 0 }
            var address = AudioObject.address(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeInput)
            let set = AudioObjectSetPropertyData(aggregate, &address, 0, nil, UInt32(size), raw)
            result.notes.append("set stream usage (last input stream only): status \(set)")
        }

        status = AudioDeviceStart(aggregate, procID)
        guard status == noErr else { throw SessionError.hal(HALError(operation: "start IO", status: status)) }
        Thread.sleep(forTimeInterval: 1.5)
        AudioDeviceStop(aggregate, procID)

        recorder.lock.lock()
        result.peaks = recorder.peaks.map(Double.init)
        result.channels = recorder.channels
        result.hasData = recorder.hasData
        result.outputBuffers = recorder.outputBuffers
        result.notes.append("callbacks: \(recorder.calls)")
        recorder.lock.unlock()
        return result
    }

    private static func fourCC(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }
        return String(bytes: bytes.map { $0 >= 32 && $0 < 127 ? $0 : 63 }, encoding: .ascii) ?? "?"
    }
}
#endif
