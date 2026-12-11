import AppKit
import Observation
import SwiftUI

// Sample data for the design round. Nothing here touches audio: every number
// is made up, and every control only changes these values.

struct SampleDevice: Identifiable, Hashable {
    let id: String
    let name: String
    /// A few letters for places with no room for the name.
    let short: String
    let symbol: String
}

/// Ten bands, 32 Hz to 16 kHz, each −12…+12 dB.
@MainActor @Observable
final class SampleEQ {
    static let bands = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let presets: [(name: String, gains: [Double])] = [
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("Bass Boost", [7, 6, 4, 2, 0, 0, 0, 0, 0, 0]),
        ("Vocal", [-3, -2, 0, 2, 4, 5, 4, 2, 0, -1]),
        ("Bright", [0, 0, 0, 0, 0, 1, 3, 5, 6, 7]),
        ("Late Night", [4, 3, 1, 0, -1, 0, 1, 2, 2, 1]),
    ]

    var isOn: Bool
    var gains: [Double]
    var preset: String

    init(preset: String = "Flat", isOn: Bool = false) {
        self.preset = preset
        self.isOn = isOn
        gains = Self.presets.first { $0.name == preset }?.gains ?? Self.presets[0].gains
    }

    func apply(_ name: String) {
        guard let match = Self.presets.first(where: { $0.name == name }) else { return }
        preset = name
        gains = match.gains
        isOn = name != "Flat"
    }
}

/// How an app's made-up sound moves, for the meters.
enum SampleSound {
    case music, video, speech, bursts, silent
}

@MainActor @Observable
final class SampleApp: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
    /// The icon's own colour, for directions that colour each app.
    let tint: Color
    let sound: SampleSound

    /// 0…4: 1 is 100%, above that is boost.
    var volume: Double
    var muted = false
    var favourite = false
    var hidden = false
    /// Left alone on purpose (call apps): no volume, no effects.
    var excluded = false
    /// Nil follows the system output.
    var routeID: String?
    let eq: SampleEQ

    init(id: String, name: String, icon: NSImage, sound: SampleSound, volume: Double, eq: SampleEQ = SampleEQ()) {
        self.id = id
        self.name = name
        self.icon = icon
        self.sound = sound
        self.volume = volume
        self.eq = eq
        tint = icon.vividColor
    }

    var percentText: String { "\(Int((volume * 100).rounded()))%" }
    var isBoosted: Bool { volume > 1.005 }
}

@MainActor @Observable
final class SampleMixer {
    let outputs = [
        SampleDevice(id: "dell", name: "DELL U2723QE", short: "DELL", symbol: "display"),
        SampleDevice(id: "speakers", name: "MacBook Pro Speakers", short: "MAC", symbol: "laptopcomputer"),
        SampleDevice(id: "airpods", name: "AirPods Pro", short: "PODS", symbol: "airpods.pro"),
        SampleDevice(id: "interface", name: "USB Audio Interface", short: "USB", symbol: "cable.connector"),
        SampleDevice(id: "livingroom", name: "Living Room", short: "AIR", symbol: "airplayaudio"),
        // A virtual device made in the routing window shows up like any other.
        SampleDevice(id: "v-stream", name: "Stream Mix", short: "MIX", symbol: "waveform"),
    ]
    let inputs = [
        SampleDevice(id: "macmic", name: "MacBook Pro Microphone", short: "MAC", symbol: "mic.fill"),
        SampleDevice(id: "airpodsmic", name: "AirPods Pro", short: "PODS", symbol: "airpods.pro"),
        SampleDevice(id: "usbmic", name: "USB Microphone", short: "USB", symbol: "mic.fill"),
        SampleDevice(id: "v-stream-in", name: "Stream Mix", short: "MIX", symbol: "waveform"),
    ]

    var outputID = "dell"
    var inputID = "macmic"
    var effectsID = "speakers"

    var outputLevel = 0.62
    var outputMuted = false
    var inputLevel = 0.8
    var inputMuted = false
    var effectsLevel = 0.5
    var effectsMuted = false
    let outputEQ = SampleEQ(preset: "Late Night", isOn: true)

    var apps: [SampleApp]
    var showHidden = false
    /// The app whose details are open, for directions that have a detail area.
    var selectedAppID: String?

    // States the owner can switch on and off from the gallery.
    var showTrouble = true
    var showWaiting = true
    var retrying = false

    /// Counts volume-key presses, so a HUD knows when to show itself.
    var keyPresses = 0

    /// Opens the routing window; set by the gallery.
    @ObservationIgnored var openRouting: () -> Void = {}

    init() {
        apps = SampleApps.make()
        selectedAppID = apps.first?.id
    }

    // MARK: Lookups

    var output: SampleDevice { outputs.first { $0.id == outputID } ?? outputs[0] }
    var input: SampleDevice { inputs.first { $0.id == inputID } ?? inputs[0] }
    var effects: SampleDevice { outputs.first { $0.id == effectsID } ?? outputs[0] }

    var pinned: [SampleApp] { apps.filter { $0.favourite && !$0.hidden } }
    var regular: [SampleApp] { apps.filter { !$0.favourite && !$0.hidden } }
    var hiddenApps: [SampleApp] { apps.filter(\.hidden) }
    /// Everything the panel lists, favourites first; hidden apps only when asked for.
    var listed: [SampleApp] { pinned + regular + (showHidden ? hiddenApps : []) }
    var selectedApp: SampleApp? { apps.first { $0.id == selectedAppID } }

    func route(of app: SampleApp) -> SampleDevice? {
        app.routeID.flatMap { id in outputs.first { $0.id == id } }
    }

    /// Where the app plays: its own output, or the system's.
    func destination(of app: SampleApp) -> SampleDevice { route(of: app) ?? output }

    // MARK: Actions

    /// "Try Again" on the row in trouble: spins for a moment, then recovers.
    func retry() {
        guard !retrying else { return }
        retrying = true
        Task {
            try? await Task.sleep(for: .milliseconds(1100))
            retrying = false
            showTrouble = false
        }
    }

    /// One press of a volume key: a sixteenth, like the real keys.
    func pressVolumeKey(up: Bool) {
        outputMuted = false
        let steps = (outputLevel * 16).rounded() + (up ? 1 : -1)
        outputLevel = min(1, max(0, steps / 16))
        keyPresses += 1
    }

    func pressMuteKey() {
        outputMuted.toggle()
        keyPresses += 1
    }
}

// MARK: - The sample apps

@MainActor
enum SampleApps {
    /// Each slot takes the first of its candidates that is installed on this
    /// Mac, so the gallery shows icons the owner knows. The last candidate of
    /// every slot ships with macOS.
    static func make() -> [SampleApp] {
        let music = app(["com.apple.Music"], "Music", .music, volume: 0.8)
        music.favourite = true
        music.eq.apply("Bass Boost")

        let browser = app(["com.apple.Safari"], "Safari", .video, volume: 1)
        browser.favourite = true

        let streaming = app(["com.spotify.client", "com.apple.podcasts"], "Podcasts", .speech, volume: 0.45)
        streaming.routeID = "airpods"

        let quiet = app(["com.google.Chrome", "org.mozilla.firefox", "com.apple.TV"], "TV", .video, volume: 2.5)

        let call = app(["us.zoom.xos", "com.microsoft.teams2", "com.apple.FaceTime"], "FaceTime", .speech, volume: 1)
        call.excluded = true

        let chat = app(["com.hnc.Discord", "com.tinyspeck.slackmacgap", "com.apple.MobileSMS"], "Messages", .bursts, volume: 0.7)
        chat.muted = true

        let player = app(["com.apple.QuickTimePlayerX"], "QuickTime Player", .silent, volume: 1)

        let mail = app(["com.apple.mail"], "Mail", .bursts, volume: 0.3)
        mail.hidden = true
        let calendar = app(["com.apple.iCal"], "Calendar", .silent, volume: 1)
        calendar.hidden = true

        return [music, browser, streaming, quiet, call, chat, player, mail, calendar]
    }

    private static func app(_ candidates: [String], _ fallbackName: String, _ sound: SampleSound, volume: Double) -> SampleApp {
        for bundleID in candidates {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { continue }
            var name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            return SampleApp(id: bundleID, name: name, icon: icon, sound: sound, volume: volume)
        }
        let generic = NSWorkspace.shared.icon(for: .applicationBundle)
        return SampleApp(id: fallbackName, name: fallbackName, icon: generic, sound: sound, volume: volume)
    }
}

extension NSImage {
    /// The icon's most colourful hue, bright enough to use as an accent.
    var vividColor: Color {
        let side = 24
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return .blue }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()

        // Average the hues as directions on the colour wheel, counting
        // colourful pixels far more than grey ones.
        var x = 0.0, y = 0.0, total = 0.0
        for row in 0..<side {
            for column in 0..<side {
                guard let color = bitmap.colorAt(x: column, y: row), color.alphaComponent > 0.5 else { continue }
                let weight = Double(color.saturationComponent * color.saturationComponent * color.brightnessComponent)
                let angle = Double(color.hueComponent) * 2 * .pi
                x += cos(angle) * weight
                y += sin(angle) * weight
                total += weight
            }
        }
        guard total > 1 else { return Color(hue: 0.6, saturation: 0.15, brightness: 0.75) }
        var hue = atan2(y, x) / (2 * .pi)
        if hue < 0 { hue += 1 }
        return Color(hue: hue, saturation: 0.72, brightness: 0.95)
    }
}
