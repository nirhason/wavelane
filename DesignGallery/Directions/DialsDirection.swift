import SwiftUI

// Direction 4, "Dials": the smallest footprint. Every app is a tile with a
// ring around its icon; the ring is the volume and the thin arc outside it is
// the sound. Clicking a tile opens its details in the strip at the bottom,
// where the precise slider, the equalizer and the output picker live.
// One sheet of glass, violet, compact type.

enum Dials {
    static let violet = Color(red: 0.56, green: 0.42, blue: 1)
    static let pink = Color(red: 1, green: 0.36, blue: 0.66)
    static let theme = Theme(accent: violet, boost: Color(red: 1, green: 0.55, blue: 0.15))
    static let width: CGFloat = 348
    static let ring = AngularGradient(
        colors: [violet, pink], center: .center, startAngle: .degrees(135), endAngle: .degrees(405)
    )
}

struct DialsPanel: View {
    let mixer: SampleMixer
    let meters: SampleMeters
    @ReducedMotion private var reduceMotion

    private let columns = Array(repeating: GridItem(.fixed(74), spacing: 6), count: 4)

    var body: some View {
        @Bindable var mixer = mixer
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 6) {
                SystemDial(
                    title: "Output", symbol: speakerSymbol(level: mixer.outputLevel, muted: mixer.outputMuted),
                    devices: mixer.outputs, selection: $mixer.outputID,
                    level: $mixer.outputLevel, muted: $mixer.outputMuted,
                    meter: { meters.output }, size: 78, warning: mixer.showTrouble
                )
                .frame(maxWidth: .infinity)
                SystemDial(
                    title: "Input", symbol: mixer.inputMuted ? "mic.slash.fill" : "mic.fill",
                    devices: mixer.inputs, selection: $mixer.inputID,
                    level: $mixer.inputLevel, muted: $mixer.inputMuted,
                    meter: { meters.input }, size: 60, warning: false
                )
                .frame(maxWidth: .infinity)
                SystemDial(
                    title: "Sound Effects", symbol: mixer.effectsMuted ? "bell.slash.fill" : "bell.fill",
                    devices: mixer.outputs, selection: $mixer.effectsID,
                    level: $mixer.effectsLevel, muted: $mixer.effectsMuted,
                    meter: { 0 }, size: 60, warning: false
                )
                .frame(maxWidth: .infinity)
            }

            if mixer.showTrouble {
                DialsNotice(
                    text: mixer.retrying ? "Trying again…" : "Software volume stopped responding",
                    busy: mixer.retrying, warning: true, action: "Try Again", perform: mixer.retry
                )
            }
            if mixer.showWaiting {
                DialsNotice(text: "Waiting for audio access…", busy: true, warning: false)
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(mixer.listed) { app in
                    AppTile(app: app, mixer: mixer, meters: meters)
                        .opacity(app.hidden ? 0.55 : 1)
                }
                Button {
                    mixer.showHidden.toggle()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: mixer.showHidden ? "eye.fill" : "eye.slash.fill")
                            .font(.system(size: 14))
                        Text(mixer.showHidden ? "Hide" : "\(mixer.hiddenApps.count) hidden")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .frame(width: 74, height: 88)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }

            if let app = mixer.selectedApp {
                DialsInspector(app: app, mixer: mixer, meters: meters)
            }
        }
        .padding(14)
        .frame(width: Dials.width)
        .surface(in: .rect(cornerRadius: 28))
        .motion(.snappy(duration: 0.25), reduced: reduceMotion, value: mixer.showHidden)
        .motion(.snappy(duration: 0.2), reduced: reduceMotion, value: mixer.selectedAppID)
    }
}

// MARK: - The ring

/// A ring open at the bottom: the thick arc is the value, the thin outer arc
/// the live level.
private struct Ring: View {
    let position: Double
    /// Where boost begins along the sweep, if this ring can boost.
    let boostFrom: Double?
    let muted: Bool
    let line: CGFloat
    let level: () -> Double
    var dashed = false

    private let sweep = 0.75

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: sweep)
                .stroke(
                    Color.primary.opacity(0.12),
                    style: StrokeStyle(lineWidth: line, lineCap: .round, dash: dashed ? [2, line + 3] : [])
                )
            if !dashed {
                let unity = boostFrom ?? 1
                Circle()
                    .trim(from: 0, to: sweep * min(position, unity))
                    .stroke(
                        muted ? AnyShapeStyle(Color.secondary.opacity(0.6)) : AnyShapeStyle(Dials.ring),
                        style: StrokeStyle(lineWidth: line, lineCap: .round)
                    )
                if position > unity {
                    Circle()
                        .trim(from: sweep * unity, to: sweep * position)
                        .stroke(
                            muted ? Color.secondary.opacity(0.6) : Dials.theme.boost,
                            style: StrokeStyle(lineWidth: line, lineCap: .round)
                        )
                }
                if boostFrom != nil {
                    // A notch at 100%.
                    Circle()
                        .trim(from: sweep * unity - 0.004, to: sweep * unity + 0.004)
                        .stroke(Color.primary.opacity(0.75), style: StrokeStyle(lineWidth: line + 4))
                }
                LevelReader(level: level) { value in
                    Circle()
                        .trim(from: 0, to: sweep * value)
                        .stroke(
                            value > 0.92 ? Color.red : Color.green,
                            style: StrokeStyle(lineWidth: 2, lineCap: .round)
                        )
                        .padding(-(line / 2 + 3.5))
                        .opacity(value > 0.01 ? 1 : 0)
                }
            }
        }
        .rotationEffect(.degrees(135))
        .padding(line / 2 + 5)
    }
}

// MARK: - System dials

private struct SystemDial: View {
    let title: String
    let symbol: String
    let devices: [SampleDevice]
    @Binding var selection: String
    @Binding var level: Double
    @Binding var muted: Bool
    let meter: () -> Double
    let size: CGFloat
    let warning: Bool

    var body: some View {
        VStack(spacing: 3) {
            CustomSlider(
                label: "\(title) volume", valueText: percent(level), position: $level,
                axis: .vertical, relativeTravel: 150, minimumDistance: 2
            ) { interaction, _ in
                ZStack {
                    Ring(position: level, boostFrom: nil, muted: muted, line: size > 70 ? 6 : 5, level: meter)
                    if interaction.dragging || interaction.hovering {
                        Text(percent(level))
                            .font(.system(size: size > 70 ? 15 : 12, weight: .semibold).monospacedDigit())
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: size > 70 ? 20 : 15, weight: .medium))
                            .foregroundStyle(muted ? .secondary : .primary)
                    }
                    if warning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.yellow)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
                .background(
                    Circle()
                        .stroke(Dials.violet, lineWidth: interaction.focused ? 2 : 0)
                        .padding(1)
                )
            }
            .frame(width: size, height: size)
            .simultaneousGesture(TapGesture().onEnded { muted.toggle() })
            .help("Drag up or down to change. Click to \(muted ? "unmute" : "mute").")
            .accessibilityAction(named: muted ? "Unmute" : "Mute") { muted.toggle() }

            Text(title)
                .font(.system(size: 11, weight: .semibold))
            DeviceMenu(title: title, devices: devices, selection: $selection) {
                HStack(spacing: 2) {
                    Text(devices.first { $0.id == selection }?.name ?? "No device")
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6.5, weight: .bold))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: 100)
                .contentShape(.rect)
            }
        }
        .frame(height: 78 + 36, alignment: .bottom)
    }
}

// MARK: - App tiles

private struct AppTile: View {
    @Bindable var app: SampleApp
    let mixer: SampleMixer
    let meters: SampleMeters

    private var selected: Bool { mixer.selectedAppID == app.id }

    var body: some View {
        VStack(spacing: 2) {
            CustomSlider(
                label: "\(app.name) volume", valueText: app.excluded ? "Excluded" : app.percentText,
                position: app.excluded ? .constant(0) : app.position,
                axis: .vertical, relativeTravel: 170, minimumDistance: 2
            ) { interaction, _ in
                ZStack {
                    Ring(
                        position: BoostScale.position(of: app.volume), boostFrom: BoostScale.unity,
                        muted: app.muted, line: 5, level: { meters.level(of: app) }, dashed: app.excluded
                    )
                    if interaction.dragging && !app.excluded {
                        Text(app.percentText)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(app.isBoosted ? Dials.theme.boost : .primary)
                    } else {
                        AppIcon(app: app, size: 28)
                            .saturation(app.muted || app.excluded ? 0.15 : 1)
                            .opacity(app.muted || app.excluded ? 0.6 : 1)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if app.favourite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.orange)
                            .padding(4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    badge.padding(3)
                }
            }
            .frame(width: 64, height: 64)

            Text(app.name)
                .font(.system(size: 10, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 68)
        }
        .frame(width: 74, height: 88)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Dials.violet.opacity(0.22) : Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Dials.violet.opacity(selected ? 0.8 : 0), lineWidth: 1.5)
        )
        .contentShape(.rect)
        .simultaneousGesture(TapGesture().onEnded { mixer.selectedAppID = app.id })
        .appActions(app)
        .help("\(app.name): click for details, drag up or down to change the volume")
        .accessibilityAction(named: "Show details") { mixer.selectedAppID = app.id }
    }

    @ViewBuilder private var badge: some View {
        if app.excluded {
            Image(systemName: "lock.fill")
                .font(.system(size: 8))
                .foregroundStyle(.secondary)
        } else if app.muted {
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 8))
                .foregroundStyle(.red)
        } else if app.routeID != nil {
            Image(systemName: mixer.destination(of: app).symbol)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Dials.violet)
        } else if app.isBoosted {
            Image(systemName: "bolt.fill")
                .font(.system(size: 8))
                .foregroundStyle(Dials.theme.boost)
        }
    }
}

// MARK: - Details strip

/// Everything about the selected app: the precise slider, boost, the
/// equalizer and the output picker.
private struct DialsInspector: View {
    @Bindable var app: SampleApp
    let mixer: SampleMixer
    let meters: SampleMeters

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                AppIcon(app: app, size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text(app.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(app.excluded ? "Left alone during calls" : (app.muted ? "Muted" : app.percentText + (app.isBoosted ? " · boosted" : "")))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(app.isBoosted && !app.excluded && !app.muted ? AnyShapeStyle(Dials.theme.boost) : AnyShapeStyle(.secondary))
                }
                Spacer(minLength: 4)
                toggle("star", on: app.favourite, label: app.favourite ? "Unpin" : "Pin to top") { app.favourite.toggle() }
                toggle("eye.slash", on: app.hidden, label: app.hidden ? "Show in list" : "Hide from list") { app.hidden.toggle() }
                toggle("lock", on: app.excluded, label: app.excluded ? "Let Wavelane control it" : "Leave it alone") { app.excluded.toggle() }
            }

            if !app.excluded {
                HStack(spacing: 8) {
                    Button { app.muted.toggle() } label: {
                        Image(systemName: speakerSymbol(level: min(1, app.volume), muted: app.muted))
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 22, height: 22)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(app.muted ? .secondary : .primary)
                    .help(app.muted ? "Unmute" : "Mute")
                    .accessibilityLabel(app.muted ? "Unmute \(app.name)" : "Mute \(app.name)")
                    DialsSlider(app: app, level: { meters.level(of: app) })
                }

                HStack(spacing: 6) {
                    EQButton(title: app.name, eq: app.eq, theme: Dials.theme, arrowEdge: .bottom) { isOn in
                        chip("slider.vertical.3", isOn ? "EQ · \(app.eq.preset)" : "Equalizer", lit: isOn)
                    }
                    RouteMenu(app: app, mixer: mixer) {
                        chip(mixer.destination(of: app).symbol, mixer.route(of: app)?.name ?? "System output", lit: app.routeID != nil)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 16, style: .continuous))
    }

    private func toggle(_ symbol: String, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: on ? "\(symbol).fill" : symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(on ? AnyShapeStyle(Dials.violet) : AnyShapeStyle(.secondary))
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(on ? 0.12 : 0.06), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func chip(_ symbol: String, _ text: String, lit: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 7, weight: .bold))
                .opacity(0.6)
        }
        .foregroundStyle(lit ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(lit ? AnyShapeStyle(Dials.violet) : AnyShapeStyle(Color.primary.opacity(0.08)), in: .capsule)
        .contentShape(.capsule)
    }
}

/// The inspector's slider: a thick track that fills, with the level as a
/// brighter band inside the fill.
private struct DialsSlider: View {
    @Bindable var app: SampleApp
    let level: () -> Double

    var body: some View {
        CustomSlider(label: "\(app.name) volume", valueText: app.percentText, position: app.position, inset: 7) { interaction, size in
            let travel = size.width - 14
            let position = BoostScale.position(of: app.volume)
            let x = 7 + travel * position
            let unityX = 7 + travel * BoostScale.unity
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.1))
                Capsule()
                    .fill(app.muted
                        ? AnyShapeStyle(Color.secondary.opacity(0.5))
                        : AnyShapeStyle(LinearGradient(colors: [Dials.violet, Dials.pink], startPoint: .leading, endPoint: .trailing)))
                    .frame(width: min(x, unityX) + 7)
                if x > unityX {
                    Capsule()
                        .fill(app.muted ? Color.secondary.opacity(0.5) : Dials.theme.boost)
                        .frame(width: x - unityX + 14)
                        .offset(x: unityX - 7)
                }
                LevelReader(level: level) { value in
                    Capsule()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: max(0, (x - 4) * value), height: 3)
                        .offset(x: 4)
                }
                Capsule()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: 1.5, height: size.height + 6)
                    .offset(x: unityX - 0.75)
                Circle()
                    .fill(.white)
                    .frame(width: 8, height: 8)
                    .shadow(color: .black.opacity(0.3), radius: 1)
                    .offset(x: x - 4)
            }
            .overlay(Capsule().stroke(Dials.violet, lineWidth: interaction.focused ? 2 : 0).padding(-3))
        }
        .frame(height: 14)
    }
}

private struct DialsNotice: View {
    let text: String
    let busy: Bool
    let warning: Bool
    var action: String?
    var perform: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            if busy {
                ProgressView().controlSize(.small)
            } else if warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
            Spacer(minLength: 4)
            if let action, !busy {
                Button(action, action: perform)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background((warning ? Color.yellow : Color.primary).opacity(warning ? 0.12 : 0.06), in: .rect(cornerRadius: 10))
    }
}

// MARK: - HUD

/// A square with one big ring.
struct DialsHUD: View {
    let mixer: SampleMixer

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Ring(
                    position: mixer.outputMuted ? 0 : mixer.outputLevel, boostFrom: nil,
                    muted: mixer.outputMuted, line: 8, level: { 0 }
                )
                VStack(spacing: 1) {
                    Image(systemName: speakerSymbol(level: mixer.outputLevel, muted: mixer.outputMuted))
                        .font(.system(size: 20, weight: .medium))
                        .contentTransition(.symbolEffect(.replace))
                    Text(mixer.outputMuted ? "Muted" : percent(mixer.outputLevel))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 96, height: 96)
            Text(mixer.output.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.bottom, 6)
        }
        .frame(width: 128, height: 128)
        .surface(in: .rect(cornerRadius: 30))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue(mixer.outputMuted ? "Muted" : percent(mixer.outputLevel))
    }
}

// MARK: - Icon and symbol

/// One ring, three-quarters turned, around a small wave.
struct DialsIcon: View {
    var size: CGFloat = 256

    var body: some View {
        IconCanvas(size: size) {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.24, green: 0.2, blue: 0.55), Color(red: 0.08, green: 0.06, blue: 0.22)],
                    startPoint: .top, endPoint: .bottom
                )
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 96, lineCap: .round))
                    .frame(width: 600, height: 600)
                    .rotationEffect(.degrees(135))
                Circle()
                    .trim(from: 0, to: 0.56)
                    .stroke(
                        AngularGradient(
                            colors: [Color(red: 0.35, green: 0.8, blue: 1), Dials.violet, Dials.pink],
                            center: .center, startAngle: .degrees(0), endAngle: .degrees(205)
                        ),
                        style: StrokeStyle(lineWidth: 96, lineCap: .round)
                    )
                    .frame(width: 600, height: 600)
                    .rotationEffect(.degrees(135))
                    .shadow(color: Dials.pink.opacity(0.5), radius: 30, y: 10)
                WaveLine(cycles: 1.5, amplitude: 1)
                    .stroke(.white, style: StrokeStyle(lineWidth: 54, lineCap: .round, lineJoin: .round))
                    .frame(width: 250, height: 110)
                IconSheen(strength: 0.2)
            }
        }
    }
}

/// A ring at menu-bar size. The arc is as long as the output is loud.
struct DialsSymbol: View {
    var level = 0.7
    var muted = false

    var body: some View {
        SymbolCanvas(muted: muted) {
            ZStack {
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .opacity(0.38)
                Circle()
                    .trim(from: 0, to: 0.75 * (muted ? 0 : max(0.04, level)))
                    .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                Circle()
                    .frame(width: 3.6, height: 3.6)
            }
            .rotationEffect(.degrees(135))
            .frame(width: 13.5, height: 13.5)
            .offset(y: 0.8)
        }
    }
}
