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

    private var volume: Float { held.value ?? app.volume }
    private var isBoosted: Bool { volume > 1 }
    private var note: AppRowNote? { AppRowNote(app) }
    private var isDimmed: Bool { app.muted || note != nil || !app.isPresent }
    private var outputs: AppOutputChoices { AppOutputChoices(app: app, devices: model.snapshot.devices) }

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: AppIcons.icon(for: app))
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
                .saturation(isDimmed ? 0.2 : 1)
                .opacity(isDimmed ? 0.6 : 1)
                .accessibilityHidden(true)
                .overlay(alignment: .bottomTrailing) { outputBadge }
            Text(app.name)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 112, alignment: .leading)
                .opacity(app.isPresent ? 1 : 0.6)
                .help(app.isPresent ? app.name : "\(app.name) is not running")

            if let note {
                Image(systemName: note.symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(note.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: note == .unsupportedOutput ? "info.circle" : "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .frame(width: 20)
                    .help(note.help)
                    .accessibilityLabel(note.help)
            } else {
                controls
            }
        }
        .frame(height: 24)
        .contentShape(.rect)
        .contextMenu { actions }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(app.name)
    }

    @ViewBuilder private var controls: some View {
        Button {
            model.send(.setAppMuted(app.id, !app.muted))
        } label: {
            Image(systemName: Symbols.volume(level: min(1, volume), muted: app.muted))
                .font(.system(size: 11, weight: .medium))
                .frame(width: 20, height: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(app.muted ? .tertiary : .secondary)
        .help(app.muted ? "Unmute" : "Mute")
        .accessibilityLabel(app.muted ? "Unmute \(app.name)" : "Mute \(app.name)")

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
        toneButton
    }

    /// Opens the equaliser and balance. In the accent colour while either
    /// is doing something to the sound.
    private var toneButton: some View {
        Button(action: onToggleTone) {
            Image(systemName: "slider.vertical.3")
                .font(.system(size: 11, weight: .medium))
                .frame(width: 20, height: 20)
                .background(Color.primary.opacity(isEditingTone ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(app.tone.isFlat ? AnyShapeStyle(.secondary) : AnyShapeStyle(Clear.accent))
        .help(app.tone.isFlat ? "Equalizer and balance" : "Equalizer and balance (in use)")
        .accessibilityLabel("Equalizer and balance for \(app.name)")
        .accessibilityValue(app.tone.isFlat ? "Off" : "In use")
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
                .help(isBoosted ? "Boosted above 100%" : "")
                .accessibilityHidden(true)
        }
    }

    /// A small mark on the icon of an app that was sent to an output of
    /// the user's choosing.
    @ViewBuilder private var outputBadge: some View {
        if let text = outputs.note, note == nil {
            Image(systemName: "arrow.up.right.circle.fill")
                .font(.system(size: 10, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Clear.accent)
                .offset(x: 4, y: 3)
                .help(text)
                .accessibilityLabel(text)
        }
    }

    @ViewBuilder private var outputMenu: some View {
        let choices = outputs
        if choices.isWorthShowing, app.exclusion == nil {
            Menu("Play On") {
                ForEach(choices.items, id: \.uid) { item in
                    Toggle(item.title, isOn: Binding(
                        get: { item.isChosen },
                        set: { _ in model.send(.setAppOutput(app.id, item.uid)) }
                    ))
                    .disabled(!item.isAvailable)
                }
            }
            Divider()
        }
    }

    @ViewBuilder private var actions: some View {
        Button(app.pinned ? "Unpin" : "Pin to Top") { model.send(.setAppPinned(app.id, !app.pinned)) }
        Button(app.hidden ? "Show in List" : "Hide from List") { model.send(.setAppHidden(app.id, !app.hidden)) }
        Divider()
        outputMenu
        if app.exclusion == nil {
            Button("Leave It Alone") { model.send(.setAppExcluded(app.id, true)) }
        } else {
            Button("Let Wavelane Control It") { model.send(.setAppExcluded(app.id, false)) }
        }
    }
}

/// App icons, looked up once each.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for app: AppState) -> NSImage {
        if let cached = cache[app.id] { return cached }
        let icon: NSImage
        if app.mainPID > 0, let running = NSRunningApplication(processIdentifier: app.mainPID)?.icon {
            icon = running
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            // Not cached: the app may be found once it runs.
            return NSWorkspace.shared.icon(for: .applicationBundle)
        }
        cache[app.id] = icon
        return icon
    }
}
