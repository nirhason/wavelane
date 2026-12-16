import AudioEngine
import SwiftUI

/// An equaliser and balance: one app's, under the app's row, or the
/// output's own, under the Output row.
struct ToneEditor: View {
    static let height: CGFloat = 212

    /// Whose it is, for the labels: an app's name, or the output's.
    let name: String
    /// The tone as the engine has it.
    let engineTone: Tone
    /// Tells this editor's throttled changes apart from another's.
    let key: String
    let model: MixerModel
    let layout: PanelLayout
    /// The command that sets this tone.
    let command: (Tone) -> EngineCommand

    @State private var held = HeldValue<Tone>()

    private var tone: Tone { held.value ?? engineTone }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                if layout.isNamingPreset {
                    PresetNameField(presets: model.presets, tone: tone) { layout.isNamingPreset = false }
                } else {
                    Text("Equalizer").font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    presetMenu
                    Toggle("Equalizer on", isOn: Binding(
                        get: { tone.equalizerOn },
                        set: { on in change(final: true) { $0.equalizerOn = on } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    // Named outright: a tint of `accentColor` comes out as the default blue.
                    .tint(Color(nsColor: .controlAccentColor))
                }
            }
            .frame(height: 20)

            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .trailing) {
                    Text("+12")
                    Spacer()
                    Text("0")
                    Spacer()
                    Text("−12")
                }
                .font(.system(size: 8, weight: .medium).monospacedDigit())
                .foregroundStyle(Clear.faint)
                .frame(width: 18, height: BandSlider.height)
                .accessibilityHidden(true)
                BandSlider(
                    label: "Preamp", caption: "Pre",
                    decibels: Binding(get: { tone.preamp }, set: { new in drag { $0.preamp = new } }),
                    onEditingChanged: editing
                )
                Rectangle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 1, height: BandSlider.height)
                    .padding(.horizontal, 3)
                ForEach(0..<Tone.bandCount, id: \.self) { band in
                    BandSlider(
                        label: "\(BandScale.label(Tone.bandFrequencies[band])) hertz",
                        caption: BandScale.label(Tone.bandFrequencies[band]),
                        decibels: Binding(get: { tone.bands[band] }, set: { new in drag { $0.bands[band] = new } }),
                        onEditingChanged: editing
                    )
                }
            }
            // Off, the bands are remembered and not heard.
            .opacity(tone.equalizerOn ? 1 : 0.45)

            HStack(spacing: 8) {
                Text("Balance").font(.system(size: 11, weight: .semibold)).foregroundStyle(Clear.quiet)
                Text("L").font(.system(size: 10)).foregroundStyle(Clear.faint)
                BalanceSlider(
                    label: "\(name) balance",
                    balance: Binding(get: { tone.balance }, set: { new in change(final: false) { $0.balance = new } }),
                    onEditingChanged: editing
                )
                Text("R").font(.system(size: 10)).foregroundStyle(Clear.faint)
            }
        }
        .padding(12)
        .frame(height: Self.height)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onChange(of: engineTone) { held.engineChanged() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Equalizer for \(name)")
    }

    private var presetMenu: some View {
        let saved = model.presets.all
        let current = TonePresets.name(matching: tone, saved: saved)
        return Menu(current ?? (tone.equalizerOn ? "Custom" : "Presets")) {
            ForEach(TonePresets.all, id: \.name) { preset in
                Button(preset.name) { use(preset) }
            }
            if !saved.isEmpty {
                Section("Your Presets") {
                    ForEach(saved, id: \.name) { preset in
                        Button(preset.name) { use(preset) }
                    }
                }
            }
            Divider()
            Button("Save as Preset…") { layout.isNamingPreset = true }
                .disabled(current != nil || !tone.equalizerOn)
            if !saved.isEmpty {
                Menu("Delete Preset") {
                    ForEach(saved, id: \.name) { preset in
                        Button(preset.name) { model.presets.delete(preset.name) }
                    }
                }
            }
        }
        .controlSize(.small)
        .fixedSize()
        .accessibilityLabel("Equalizer presets for \(name)")
    }

    private func use(_ preset: TonePreset) {
        change(final: true) {
            $0.bands = preset.bands
            $0.preamp = preset.preamp
            $0.equalizerOn = true
        }
    }

    /// Moving a band is asking to hear it: the equaliser comes on.
    private func drag(_ edit: (inout Tone) -> Void) {
        change(final: false) {
            edit(&$0)
            $0.equalizerOn = true
        }
    }

    private func change(final: Bool, _ edit: (inout Tone) -> Void) {
        var new = tone
        edit(&new)
        guard new != tone else { return }
        held.set(new)
        if final {
            model.flushThrottled()
            model.send(command(new))
        } else {
            model.sendThrottled(command(new), key: key)
        }
    }

    private func editing(_ began: Bool) {
        if began {
            held.begin()
        } else {
            held.end()
            model.flushThrottled()
            if let final = held.value { model.send(command(final)) }
        }
    }
}

/// Takes the place of the equaliser's title while a preset is being named,
/// so that the bands stay in sight and the panel stays open.
private struct PresetNameField: View {
    let presets: SavedPresets
    let tone: Tone
    let onDone: () -> Void

    @State private var name = ""
    @FocusState private var typing: Bool

    private var check: SavedPresets.NameCheck { presets.check(name) }
    private var canSave: Bool { check == .new || check == .replaces }

    var body: some View {
        HStack(spacing: 8) {
            TextField("Preset name", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($typing)
                .onSubmit(save)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            if check == .builtIn {
                Text("Name in use").font(.system(size: 11)).foregroundStyle(Clear.quiet).fixedSize()
            }
            Button("Cancel", action: onDone)
            Button(check == .replaces ? "Replace" : "Save", action: save).disabled(!canSave)
        }
        .controlSize(.small)
        .onAppear { typing = true }
    }

    private func save() {
        if presets.save(name, from: tone) { onDone() }
    }
}

/// One band: a short upright slider, no change in the middle.
struct BandSlider: View {
    let label: String
    let caption: String
    @Binding var decibels: Float
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var dragging = false
    @State private var hovering = false
    @State private var presses = DoublePress()
    @State private var wasReset = false
    @FocusState private var focused: Bool
    private let thumb: CGFloat = 12
    static let height: CGFloat = 104
    private let height = Self.height

    private var ringed: Bool { focused && KeyboardUse.shared.isActive }
    private var showsValue: Bool { dragging || hovering || ringed }

    private func nudge(_ steps: Int) {
        let moved = BandScale.nudged(decibels, by: steps)
        guard moved != decibels else { return }
        onEditingChanged(true)
        decibels = moved
        onEditingChanged(false)
    }

    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { geometry in
                let y = BandScale.y(for: decibels, height: height, inset: thumb / 2)
                let middle = height / 2
                ZStack(alignment: .top) {
                    Capsule()
                        .fill(Color.primary.opacity(0.13))
                        .frame(width: 4, height: height)
                    Rectangle()
                        .fill(Clear.accent)
                        .frame(width: 4, height: abs(y - middle))
                        .offset(y: min(y, middle))
                    Rectangle()
                        .fill(Color.primary.opacity(0.3))
                        .frame(width: 9, height: 1)
                        .offset(y: middle - 0.5)
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.28), radius: 1.5, y: 1)
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                        .overlay(Circle().stroke(Clear.accent, lineWidth: ringed ? 2.5 : 0).padding(-2.5))
                        .frame(width: thumb, height: thumb)
                        .scaleEffect(dragging ? 1.12 : 1)
                        .offset(y: y - thumb / 2)
                }
                .frame(width: geometry.size.width, height: height, alignment: .top)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            guard !wasReset else { return }
                            if !dragging {
                                dragging = true
                                onEditingChanged(true)
                                // A double-click puts the band back in the middle.
                                if presses.began(at: gesture.startLocation, time: gesture.time) {
                                    wasReset = true
                                    decibels = 0
                                    return
                                }
                            }
                            decibels = BandScale.decibels(atY: gesture.location.y, height: height, inset: thumb / 2)
                        }
                        .onEnded { gesture in
                            presses.ended(movedBy: hypot(gesture.translation.width, gesture.translation.height))
                            wasReset = false
                            guard dragging else { return }
                            dragging = false
                            onEditingChanged(false)
                        }
                )
            }
            .frame(height: height)
            Text(showsValue ? BandScale.text(decibels).replacingOccurrences(of: " dB", with: "") : caption)
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(showsValue ? Color.primary : Clear.quiet)
                .lineLimit(1)
                .fixedSize()
                .frame(height: 11)
        }
        .frame(maxWidth: .infinity)
        .onHover { hovering = $0 }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .rightArrow], phases: [.down, .repeat]) { _ in
            nudge(1)
            return .handled
        }
        .onKeyPress(keys: [.downArrow, .leftArrow], phases: [.down, .repeat]) { _ in
            nudge(-1)
            return .handled
        }
        .accessibilityRepresentation {
            Slider(
                value: Binding(get: { Double(decibels) }, set: { decibels = Float($0) }),
                in: Double(-Tone.maximumDecibels)...Double(Tone.maximumDecibels), step: 0.5
            ) { Text(label) }
                .accessibilityValue(BandScale.text(decibels))
        }
    }
}

/// Left to right, with the fill growing from the middle.
struct BalanceSlider: View {
    let label: String
    @Binding var balance: Float
    var onEditingChanged: (Bool) -> Void = { _ in }

    private let thumb: CGFloat = 14

    var body: some View {
        TrackSlider(
            label: label, valueText: BalanceScale.text(balance),
            position: Binding(
                get: { BalanceScale.position(of: balance) },
                set: { balance = BalanceScale.balance(at: $0) }
            ),
            inset: thumb / 2, resetPosition: 0.5, onEditingChanged: onEditingChanged
        ) { interaction, size in
            let travel = max(0, size.width - thumb)
            let x = thumb / 2 + travel * BalanceScale.position(of: balance)
            let middle = size.width / 2
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.13))
                    .frame(height: 4)
                Rectangle()
                    .fill(Clear.accent)
                    .frame(width: abs(x - middle), height: 4)
                    .offset(x: min(x, middle))
                Capsule()
                    .fill(Color.primary.opacity(0.35))
                    .frame(width: 1.5, height: 9)
                    .offset(x: middle - 0.75)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                    .overlay(Circle().stroke(Clear.accent, lineWidth: interaction.focused ? 2.5 : 0).padding(-2.5))
                    .frame(width: thumb, height: thumb)
                    .scaleEffect(interaction.dragging ? 1.12 : 1)
                    .offset(x: x - thumb / 2)
            }
            .help(BalanceScale.text(balance))
        }
        .frame(height: 18)
    }
}

/// Opens an equaliser and balance. In the accent colour on a tint of it
/// while either is switched on, and pale while neither is.
struct ToneButton: View {
    /// Whose equaliser it opens: an app's name, or "Output".
    let name: String
    let inUse: Bool
    let isEditing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "slider.vertical.3")
                .font(.system(size: 11, weight: inUse ? .bold : .medium))
                .frame(width: 24, height: 22)
                .background(
                    inUse ? AnyShapeStyle(Clear.accent.opacity(0.22)) : AnyShapeStyle(Color.primary.opacity(isEditing ? 0.1 : 0)),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(inUse ? AnyShapeStyle(Clear.accent) : AnyShapeStyle(Clear.quiet))
        .help(inUse ? "Equalizer and balance: on" : "Equalizer and balance: off")
        .accessibilityLabel("Equalizer and balance for \(name)")
        .accessibilityValue(inUse ? "On" : "Off")
    }
}
