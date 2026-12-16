import AppKit
import AudioEngine

/// How loud the system's alerts are beside everything else, which macOS keeps
/// as a setting of its own ("Alert volume" in System Settings > Sound).
///
/// It is a part of the output's volume: alerts follow the output up and down
/// and cannot be louder than it. An app that plays its own sounds instead of
/// asking the system to is not touched by it; its own row is for that.
@MainActor @Observable
final class AlertVolume {
    /// Where the setting is kept. The real one is macOS.
    struct Store {
        var read: @MainActor () -> Float?
        var write: @MainActor (Float) -> Void
        /// Lets the user hear what was chosen.
        var preview: @MainActor () -> Void = {}
    }

    /// Nil until it has been read, or if macOS does not tell.
    private(set) var level: Float?
    var isMuted: Bool { level == 0 }

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let defaults: UserDefaults?
    /// What to come back to from silence.
    @ObservationIgnored private var lastHeard: Float
    @ObservationIgnored private var lastWrite: ContinuousClock.Instant?

    private static let key = "alertVolumeBeforeMute"
    private static let fallback: Float = 0.5

    init(store: Store, defaults: UserDefaults? = nil) {
        self.store = store
        self.defaults = defaults
        lastHeard = (defaults?.object(forKey: Self.key) as? Float).flatMap { $0 > 0 && $0 <= 1 ? $0 : nil } ?? Self.fallback
    }

    /// It may have been changed in System Settings, which tells nobody.
    func refresh() {
        let now = store.read()
        if now != level { level = now }
    }

    /// `final` is false while a slider is being dragged: macOS is then told a
    /// few times a second, and always of the last one.
    func set(_ wanted: Float, final: Bool = true) {
        let new = min(max(wanted, 0), 1)
        level = new
        let now = ContinuousClock.now
        if !final, let lastWrite, lastWrite.duration(to: now) < .milliseconds(60) { return }
        lastWrite = now
        store.write(new)
        guard final else { return }
        if new > 0 { remember(new) }
        store.preview()
    }

    func setMuted(_ muted: Bool) {
        guard muted != isMuted else { return }
        if muted, let level { remember(level) }
        set(muted ? 0 : lastHeard)
    }

    private func remember(_ heard: Float) {
        lastHeard = heard
        defaults?.set(heard, forKey: Self.key)
    }

    /// As the panel's rows take it. The "device" is only a name for the row.
    var state: EndpointState? {
        level.map { EndpointState(deviceUID: "alerts", level: $0, muted: isMuted, control: .hardware) }
    }
}

extension AlertVolume.Store {
    /// The one public way to this setting: the `set volume` command that is a
    /// part of macOS. It runs inside this app and asks for no permission.
    static let system = AlertVolume.Store(
        read: {
            run("alert volume of (get volume settings)").map { Float($0.int32Value) / 100 }
        },
        write: { _ = run("set volume alert volume \(Int(($0 * 100).rounded()))") },
        preview: { NSSound.beep() }
    )

    /// Touches nothing: for tests and sample data.
    @MainActor static func inMemory(_ start: Float) -> AlertVolume.Store {
        @MainActor final class Box { var value: Float; init(_ value: Float) { self.value = value } }
        let box = Box(start)
        return AlertVolume.Store(read: { box.value }, write: { box.value = $0 })
    }

    @MainActor private static func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }
}
