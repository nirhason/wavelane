import SwiftUI

// Direction 1, "Clear": one quiet sheet of glass and a plain list. Thin
// sliders in the system accent colour, a hairline meter under each, numbers
// only while a slider is being touched.

enum Clear {
    static let theme = Theme(accent: .accentColor, boost: .orange)
    static let width: CGFloat = 400
}

struct ClearPanel: View {
    let mixer: SampleMixer
    let meters: SampleMeters
    @ReducedMotion private var reduceMotion

    var body: some View {
        @Bindable var mixer = mixer
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                ClearEndpoint(
                    title: "Output", symbol: speakerSymbol(level: mixer.outputLevel, muted: mixer.outputMuted),
                    devices: mixer.outputs, selection: $mixer.outputID,
                    level: $mixer.outputLevel, muted: $mixer.outputMuted,
                    meter: { meters.output }, eq: mixer.outputEQ
                )
                if mixer.showTrouble {
                    ClearNotice(
                        text: mixer.retrying ? "Trying again…" : "Software volume stopped responding",
                        busy: mixer.retrying, action: "Try Again", perform: mixer.retry
                    )
                    .transition(.opacity)
                }
                ClearEndpoint(
                    title: "Input", symbol: mixer.inputMuted ? "mic.slash.fill" : "mic.fill",
                    devices: mixer.inputs, selection: $mixer.inputID,
                    level: $mixer.inputLevel, muted: $mixer.inputMuted,
                    meter: { meters.input }, eq: nil
                )
                ClearEndpoint(
                    title: "Sound Effects", symbol: mixer.effectsMuted ? "bell.slash.fill" : "bell.fill",
                    devices: mixer.outputs, selection: $mixer.effectsID,
                    level: $mixer.effectsLevel, muted: $mixer.effectsMuted,
                    meter: { 0 }, eq: nil
                )
            }

            Divider().padding(.vertical, 12)

            VStack(alignment: .leading, spacing: 9) {
                if !mixer.pinned.isEmpty {
                    caption("Pinned", symbol: "pin.fill")
                    ForEach(mixer.pinned) { ClearAppRow(app: $0, mixer: mixer, meters: meters) }
                }
                HStack(spacing: 6) {
                    caption("Apps", symbol: nil)
                    Spacer()
                    if mixer.showWaiting {
                        ProgressView().controlSize(.mini)
                        Text("Waiting for audio access…")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, mixer.pinned.isEmpty ? 0 : 5)
                ForEach(mixer.regular) { ClearAppRow(app: $0, mixer: mixer, meters: meters) }
                if mixer.showHidden {
                    caption("Hidden", symbol: "eye.slash.fill").padding(.top, 5)
                    ForEach(mixer.hiddenApps) { ClearAppRow(app: $0, mixer: mixer, meters: meters).opacity(0.6) }
                }
            }

            Divider().padding(.vertical, 10)

            HStack {
                Button {
                    mixer.showHidden.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mixer.showHidden ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                        Text(mixer.showHidden ? "Hide hidden apps" : "\(mixer.hiddenApps.count) hidden")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Spacer()
                // The way into the routing window: virtual devices and
                // what feeds them.
                Button(action: mixer.openRouting) {
                    HStack(spacing: 4) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 10, weight: .medium))
                        Text("Routing…")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .frame(height: 22)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Virtual devices and what feeds them")
                GearMenu(mixer: mixer) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
            }
        }
        .padding(16)
        .frame(width: Clear.width)
        .surface(in: .rect(cornerRadius: 26))
        .motion(.snappy(duration: 0.25), reduced: reduceMotion, value: mixer.showHidden)
        .motion(.snappy(duration: 0.25), reduced: reduceMotion, value: mixer.showTrouble)
    }

    private func caption(_ text: String, symbol: String?) -> some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 8, weight: .semibold))
            }
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(.secondary)
    }
}

// MARK: - Rows

private struct ClearEndpoint: View {
    let title: String
    let symbol: String
    let devices: [SampleDevice]
    @Binding var selection: String
    @Binding var level: Double
    @Binding var muted: Bool
    let meter: () -> Double
    let eq: SampleEQ?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                DeviceMenu(title: title, devices: devices, selection: $selection) {
                    HStack(spacing: 4) {
                        Text(devices.first { $0.id == selection }?.name ?? "No device")
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
            }
            HStack(spacing: 8) {
                Button { muted.toggle() } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 22, height: 20)
                        .contentShape(.rect)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .foregroundStyle(muted ? .secondary : .primary)
                .help(muted ? "Unmute" : "Mute")
                .accessibilityLabel(muted ? "Unmute \(title)" : "Mute \(title)")

                ClearSlider(
                    label: "\(title) volume", valueText: percent(level), position: $level,
                    boostFrom: nil, muted: muted, level: meter
                )

                if let eq {
                    EQButton(title: "System output", eq: eq, theme: Clear.theme) { isOn in
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isOn ? AnyShapeStyle(Clear.theme.accent) : AnyShapeStyle(.secondary))
                            .frame(width: 22, height: 20)
                            .contentShape(.rect)
                    }
                }
            }
        }
    }
}

private struct ClearAppRow: View {
    @Bindable var app: SampleApp
    let mixer: SampleMixer
    let meters: SampleMeters

    var body: some View {
        HStack(spacing: 8) {
            AppIcon(app: app, size: 22)
                .saturation(app.muted || app.excluded ? 0.2 : 1)
                .opacity(app.muted || app.excluded ? 0.6 : 1)
            Text(app.name)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 82, alignment: .leading)

            if app.excluded {
                Image(systemName: "phone.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text("Left alone during calls")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .frame(width: 20)
                    .help("Excluded: Wavelane does not touch this app")
            } else {
                Button { app.muted.toggle() } label: {
                    Image(systemName: speakerSymbol(level: min(1, app.volume), muted: app.muted))
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 20, height: 20)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(app.muted ? .tertiary : .secondary)
                .help(app.muted ? "Unmute" : "Mute")
                .accessibilityLabel(app.muted ? "Unmute \(app.name)" : "Mute \(app.name)")

                ClearSlider(
                    label: "\(app.name) volume", valueText: app.percentText, position: app.position,
                    boostFrom: BoostScale.unity, muted: app.muted, level: { meters.level(of: app) }
                )

                // Always takes its place, so that the slider keeps its length
                // when a drag crosses 100% and the thumb stays under the pointer.
                Text(app.isBoosted ? app.percentText : "")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Clear.theme.boost)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: 32, alignment: .leading)
                    .help(app.isBoosted ? "Boosted above 100%" : "")
                    .accessibilityHidden(true)

                EQButton(title: app.name, eq: app.eq, theme: Clear.theme) { isOn in
                    Image(systemName: "slider.vertical.3")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isOn ? AnyShapeStyle(Clear.theme.accent) : AnyShapeStyle(.tertiary))
                        .frame(width: 18, height: 20)
                        .contentShape(.rect)
                }
                RouteMenu(app: app, mixer: mixer) {
                    Image(systemName: mixer.destination(of: app).symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(app.routeID == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Clear.theme.accent))
                        .frame(width: 20, height: 20)
                        .contentShape(.rect)
                }
            }
        }
        .frame(height: 24)
        .contentShape(.rect)
        .appActions(app)
    }
}

private struct ClearNotice: View {
    let text: String
    var busy = false
    var action: String?
    var perform: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
            }
            Text(text)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action, !busy {
                Button(action, action: perform)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
        .frame(minHeight: 22)
    }
}

// MARK: - Slider

/// A thin track with a round white thumb. The meter is a hairline just under
/// the track; the value appears above the thumb only while it is in use.
/// Also used by the routing window, which follows this direction.
struct ClearSlider: View {
    let label: String
    let valueText: String
    @Binding var position: Double
    /// Where boost begins along the track, for sliders that go past 100%.
    let boostFrom: Double?
    let muted: Bool
    let level: () -> Double

    private let thumb: CGFloat = 16

    var body: some View {
        CustomSlider(label: label, valueText: valueText, position: $position, inset: thumb / 2) { interaction, size in
            let travel = size.width - thumb
            let x = thumb / 2 + travel * position
            let unityX = boostFrom.map { thumb / 2 + travel * $0 } ?? size.width
            let accent = muted ? Color.secondary : Clear.theme.accent
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.13))
                    .frame(height: 4)
                if boostFrom != nil {
                    // The stretch of the track that is boost, and a tick at 100%.
                    Capsule()
                        .fill(Clear.theme.boost.opacity(0.28))
                        .frame(width: size.width - unityX, height: 4)
                        .offset(x: unityX)
                    Capsule()
                        .fill(Color.primary.opacity(0.35))
                        .frame(width: 1.5, height: 9)
                        .offset(x: unityX - 0.75)
                }
                Capsule()
                    .fill(accent)
                    .frame(width: min(x, unityX), height: 4)
                if x > unityX {
                    Rectangle()
                        .fill(muted ? Color.secondary : Clear.theme.boost)
                        .frame(width: x - unityX, height: 4)
                        .offset(x: unityX)
                }
                LevelReader(level: level) { value in
                    Capsule()
                        .fill(value > 0.92 ? Color.red : Color.primary.opacity(0.55))
                        .frame(width: max(0, travel * value), height: 2)
                        .opacity(value > 0.005 ? 1 : 0)
                        .offset(x: thumb / 2, y: 6)
                }
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                    .overlay(Circle().stroke(Clear.theme.accent, lineWidth: interaction.focused ? 2.5 : 0).padding(-2.5))
                    .frame(width: thumb, height: thumb)
                    .scaleEffect(interaction.dragging ? 1.12 : 1)
                    .offset(x: x - thumb / 2)
            }
            .overlay(alignment: .topLeading) {
                if interaction.dragging || interaction.hovering {
                    Text(valueText)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                        .fixedSize()
                        .alignmentGuide(.leading) { $0.width / 2 - x }
                        .offset(y: -17)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 20)
    }
}

// MARK: - HUD

/// A small pill: glyph, device, one thin bar.
struct ClearHUD: View {
    let mixer: SampleMixer

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: speakerSymbol(level: mixer.outputLevel, muted: mixer.outputMuted))
                .font(.system(size: 18, weight: .medium))
                .frame(width: 28)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 7) {
                Text(mixer.output.name)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.18))
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: geometry.size.width * (mixer.outputMuted ? 0 : mixer.outputLevel))
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(.horizontal, 20)
        .frame(width: 250, height: 56)
        .surface(in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue(mixer.outputMuted ? "Muted" : percent(mixer.outputLevel))
    }
}

// MARK: - Icon and symbol

/// A wave running between two lanes, on clear blue glass.
struct ClearIcon: View {
    var size: CGFloat = 256

    var body: some View {
        IconCanvas(size: size) {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.55, green: 0.86, blue: 1), Color(red: 0.13, green: 0.47, blue: 0.98), Color(red: 0.09, green: 0.25, blue: 0.78)],
                    startPoint: .top, endPoint: .bottom
                )
                // The two lanes.
                VStack(spacing: 372) {
                    Capsule().fill(.white.opacity(0.5)).frame(width: 600, height: 54)
                    Capsule().fill(.white.opacity(0.5)).frame(width: 600, height: 54)
                }
                // The wave between them.
                WaveLine(cycles: 1.5, amplitude: 1)
                    .stroke(.white, style: StrokeStyle(lineWidth: 92, lineCap: .round, lineJoin: .round))
                    .frame(width: 560, height: 210)
                    .shadow(color: Color(red: 0, green: 0.15, blue: 0.5).opacity(0.45), radius: 26, y: 18)
                IconSheen()
            }
        }
    }
}

/// The same idea at menu-bar size. The wave grows with the output volume and
/// lies flat when muted.
struct ClearSymbol: View {
    var level = 0.7
    var muted = false

    var body: some View {
        SymbolCanvas(muted: muted) {
            ZStack {
                VStack(spacing: 10.4) {
                    Capsule().frame(width: 16, height: 1.6)
                    Capsule().frame(width: 16, height: 1.6)
                }
                .opacity(0.55)
                WaveLine(cycles: 1.5, amplitude: muted ? 0 : 0.35 + 0.65 * level)
                    .stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                    .frame(width: 15, height: 6.6)
            }
        }
    }
}
