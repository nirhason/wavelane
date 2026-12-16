import AudioEngine
import SwiftUI

/// One app's equaliser and balance. Opens under the app's row.
struct ToneEditor: View {
    let app: AppState
    let model: MixerModel

    @State private var held = HeldValue<Tone>()

    private var tone: Tone { held.value ?? app.tone }
    private var key: String { "tone:\(app.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { tone.equalizerOn },
                    set: { on in change(final: true) { $0.equalizerOn = on } }
                )) {
                    Text("Equalizer").font(.system(size: 11, weight: .semibold))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                Spacer()
                Menu {
                    ForEach(TonePresets.all, id: \.name) { preset in
                        Button(preset.name) {
                            change(final: true) {
                                $0.bands = preset.bands
                                $0.preamp = 0
                                $0.equalizerOn = true
                            }
                        }
                    }
                } label: {
                    Text(TonePresets.name(matching: tone) ?? (tone.equalizerOn ? "Custom" : "Presets"))
                        .font(.system(size: 11))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Equalizer presets for \(app.name)")
            }

            HStack(alignment: .top, spacing: 0) {
                BandSlider(
                    label: "Preamp", caption: "Pre",
                    decibels: Binding(get: { tone.preamp }, set: { new in drag { $0.preamp = new } }),
                    onEditingChanged: editing
                )
                Rectangle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 1, height: 70)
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
                Text("Balance").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Text("L").font(.system(size: 10)).foregroundStyle(.tertiary)
                BalanceSlider(
                    label: "\(app.name) balance",
                    balance: Binding(get: { tone.balance }, set: { new in change(final: false) { $0.balance = new } }),
                    onEditingChanged: editing
                )
                Text("R").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onChange(of: app.tone) { held.engineChanged() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Equalizer for \(app.name)")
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
            model.send(.setAppTone(app.id, new))
        } else {
            model.sendThrottled(.setAppTone(app.id, new), key: key)
        }
    }

    private func editing(_ began: Bool) {
        if began {
            held.begin()
        } else {
            held.end()
            model.flushThrottled()
            if let final = held.value { model.send(.setAppTone(app.id, final)) }
        }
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
    @FocusState private var focused: Bool
    private let thumb: CGFloat = 12
    private let height: CGFloat = 70

    private var showsValue: Bool { dragging || hovering || focused }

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
                        .overlay(Circle().stroke(Clear.accent, lineWidth: focused ? 2.5 : 0).padding(-2.5))
                        .frame(width: thumb, height: thumb)
                        .scaleEffect(dragging ? 1.12 : 1)
                        .offset(y: y - thumb / 2)
                }
                .frame(width: geometry.size.width, height: height, alignment: .top)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            if !dragging {
                                dragging = true
                                onEditingChanged(true)
                            }
                            decibels = BandScale.decibels(atY: gesture.location.y, height: height, inset: thumb / 2)
                        }
                        .onEnded { _ in
                            guard dragging else { return }
                            dragging = false
                            onEditingChanged(false)
                        }
                )
            }
            .frame(height: height)
            Text(showsValue ? BandScale.text(decibels).replacingOccurrences(of: " dB", with: "") : caption)
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(showsValue ? .primary : .secondary)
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
            inset: thumb / 2, onEditingChanged: onEditingChanged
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
