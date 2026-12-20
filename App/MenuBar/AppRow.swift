import AppKit
import AudioEngine
import SwiftUI

/// One app: its icon and name, mute, a slider that goes on past 100% into
/// boost, and a hairline meter of what it is playing.
struct AppRow: View {
    let app: AppState
    let model: MixerModel
    let meters: MeterModel
    /// Whether this app's equaliser is open under the row.
    var isEditingTone = false
    var onToggleTone: () -> Void = {}

    @State private var held = HeldValue<Float>()
    @State private var hovering = false

    private var volume: Float { held.value ?? app.volume }
    private var isBoosted: Bool { volume > 1 }
    private var note: AppRowNote? { AppRowNote(app) }
    private var isDimmed: Bool { app.muted || note != nil || !app.isPresent }
    private var also: AlsoOutputChoices {
        model.alsoOutputs(app.alsoOutputs, first: app.outputDeviceUID ?? app.heardOn ?? model.snapshot.output.deviceUID)
    }
    private var outputs: AppOutputChoices {
        AppOutputChoices(
            app: app, devices: model.outputDevices(keeping: app.outputDeviceUID),
            all: model.snapshot.devices, inUse: model.snapshot.output.deviceUID
        )
    }
    /// The user sent the app somewhere, here in the panel.
    private var isSent: Bool { (outputs.chosenDevice != nil) || !also.playing.isEmpty }

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: AppIcons.icon(for: app))
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
                .saturation(isDimmed ? 0.2 : 1)
                .opacity(isDimmed ? 0.6 : 1)
                .accessibilityHidden(true)
                .overlay(alignment: .topLeading) {
                    PinButton(name: app.name, pinned: app.pinned, isNear: hovering) {
                        model.send(.setAppPinned(app.id, !app.pinned))
                    }
                    .offset(x: -8, y: -6)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                    .font(.system(size: 12.5))
                // Only an app that plays somewhere of its own says where: the
                // rest play on the output named at the top of the panel. In
                // the accent colour when it was sent there from here.
                if note == nil, let place = outputs.place(and: also.playing) {
                    Text(place)
                        .font(.system(size: 10))
                        .foregroundStyle(outputs.isAway ? Clear.faint : isSent ? Clear.accentText : Clear.quiet)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: 104, alignment: .leading)
                .opacity(app.isPresent ? 1 : 0.6)
                .help(app.isPresent ? app.name : "\(app.name) is not open. What you set here waits for it.")

            if let note {
                Image(systemName: note.symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(Clear.faint)
                Text(note.text)
                    .font(.system(size: 11))
                    .foregroundStyle(Clear.quiet)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: note == .unsupportedOutput ? "info.circle" : "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Clear.faint)
                    .frame(width: 20)
                    .help(note.help)
                    .accessibilityLabel(note.help)
            } else {
                controls
            }
        }
        .frame(height: 34)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .contextMenu { actions }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(app.name)
    }

    @ViewBuilder private var controls: some View {
        MuteButton(
            name: app.name, symbol: Symbols.volume(level: min(1, volume), muted: app.muted),
            muted: app.muted, size: 11, prominent: false
        ) { model.send(.setAppMuted(app.id, !app.muted)) }

        ClearSlider(
            label: "\(app.name) volume", valueText: Percent.text(volume),
            position: Binding(
                get: { BoostScale.position(of: volume) },
                set: { position in
                    let new = BoostScale.volume(at: position)
                    held.set(new)
                    model.sendThrottled(.setAppVolume(app.id, new), key: "app:\(app.id)")
                }
            ),
            boostFrom: BoostScale.unity, muted: app.muted,
            resetPosition: BoostScale.unity,
            meter: { [meters, id = app.id] in meters.reading(id) },
            onEditingChanged: { editing in
                if editing {
                    held.begin()
                } else {
                    held.end()
                    model.flushThrottled()
                    if let final = held.value { model.send(.setAppVolume(app.id, final)) }
                }
            }
        )
        .onChange(of: app.volume) { held.engineChanged() }

        trailing
        HStack(spacing: 4) {
            toneButton
            outputButton
        }
    }

    /// Opens the equaliser and balance. In the accent colour while either
    /// is doing something to the sound.
    private var toneButton: some View {
        ToneButton(name: app.name, inUse: app.tone.isSwitchedOn, isEditing: isEditingTone, action: onToggleTone)
    }

    /// Always takes its place, so that the slider keeps its length when a
    /// drag crosses 100% and the thumb stays under the pointer.
    @ViewBuilder private var trailing: some View {
        if case .quarantined = app.status {
            Button {
                model.send(.retryApp(app.id))
            } label: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.yellow)
                    .frame(width: 32, height: 20, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Volume control for \(app.name) stopped responding. Click to try again.")
            .accessibilityLabel("Try again for \(app.name)")
        } else {
            Text(isBoosted ? Percent.text(volume) : "")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(Clear.boost)
                .lineLimit(1)
                .fixedSize()
                .frame(width: 32, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture(count: 2) { model.send(.setAppVolume(app.id, 1)) }
                .help(isBoosted ? "Boosted above 100%. Double-click to go back to 100%" : "")
                .accessibilityHidden(true)
        }
    }

    /// Where the app plays: the symbol of its output, in the accent colour
    /// when the user chose one for it.
    private var outputButton: some View {
        let choices = outputs
        let device = choices.chosenDevice ?? choices.elsewhere ?? model.device(model.snapshot.output.deviceUID)
        return Menu {
            Section("Play \(app.name) on") {
                ForEach(choices.items, id: \.uid) { item in
                    Toggle(isOn: Binding(
                        get: { item.isChosen },
                        set: { _ in model.send(.setAppOutput(app.id, item.uid)) }
                    )) {
                        if let device = model.device(item.uid) {
                            Label(item.title, systemImage: device.outputKind.symbol)
                                .labelStyle(.titleAndIcon)
                        } else {
                            Text(item.title)
                        }
                    }
                    .disabled(!item.isAvailable)
                }
            }
            AlsoOutputsMenu(choices: also) { model.send(.setAppAlsoOutputs(app.id, $0)) }
        } label: {
            Group {
                if choices.isAway {
                    Image(systemName: "cable.connector.slash").font(.system(size: 11, weight: .medium))
                } else {
                    OutputSymbol(kind: device?.outputKind ?? .speakers, isBluetooth: device?.transport == .bluetooth)
                }
            }
            .foregroundStyle(isSent && !choices.isAway ? Clear.accent : Clear.quiet)
            .frame(width: 24, height: 22)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(choices.help)
        .accessibilityLabel("Output for \(app.name)")
        .accessibilityValue(choices.ownPlace ?? "Automatic")
    }

    @ViewBuilder private var actions: some View {
        Button(app.pinned ? "Unpin" : "Pin to Top") { model.send(.setAppPinned(app.id, !app.pinned)) }
        Button(app.hidden ? "Show in List" : "Hide from List") { model.send(.setAppHidden(app.id, !app.hidden)) }
        Divider()
        if app.exclusion == nil {
            Button("Leave It Alone") { model.send(.setAppExcluded(app.id, true)) }
        } else {
            Button("Let Wavelane Control It") { model.send(.setAppExcluded(app.id, false)) }
        }
    }
}

/// The pin on an app's icon: always there, so that it can be found, and in
/// the accent colour once the app is pinned.
private struct PinButton: View {
    let name: String
    let pinned: Bool
    /// The pointer is on the row.
    let isNear: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "pin.fill")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(pinned ? AnyShapeStyle(.white) : AnyShapeStyle(Clear.quiet))
                .frame(width: 15, height: 15)
                .background {
                    Circle().fill(pinned ? AnyShapeStyle(Clear.accent) : AnyShapeStyle(Color(nsColor: .windowBackgroundColor)))
                    Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                }
                .opacity(pinned || isNear ? 1 : 0.85)
                .padding(2)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(pinned ? "Unpin \(name)" : "Keep \(name) at the top, open or not")
        .accessibilityLabel(pinned ? "Unpin \(name)" : "Pin \(name)")
    }
}

/// Names of installed apps, looked up once each.
@MainActor
enum AppNames {
    private static var cache: [String: String] = [:]

    static func installed(_ id: String) -> String? {
        if let cached = cache[id] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let name = InstalledApps.name(of: url)
        cache[id] = name
        return name
    }
}

/// App icons, looked up once each.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for app: AppState) -> NSImage { icon(forBundle: app.id, mainPID: app.mainPID) }

    static func icon(forBundle id: String, mainPID: Int32 = 0) -> NSImage {
        if let cached = cache[id] { return cached }
        let icon: NSImage
        if mainPID > 0, let running = NSRunningApplication(processIdentifier: mainPID)?.icon {
            icon = running
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            // Not cached: the app may be found once it runs.
            return NSWorkspace.shared.icon(for: .applicationBundle)
        }
        cache[id] = icon
        return icon
    }
}
