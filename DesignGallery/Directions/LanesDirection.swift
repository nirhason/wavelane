import SwiftUI

// Direction 3, "Lanes": no panel at all, only pieces of glass floating over
// the desktop. Every app is a lane: the lane's filled part is its volume, the
// ripple inside it is its sound, and it is dragged anywhere along its length.
// Each lane takes the colour of its app. Rounded type, the most glass.

enum Lanes {
    static let teal = Color(red: 0.13, green: 0.76, blue: 0.74)
    static let theme = Theme(accent: teal, boost: Color(red: 1, green: 0.38, blue: 0.33), design: .rounded)
    static let width: CGFloat = 388
    static let gap: CGFloat = 7

    static func font(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

struct LanesPanel: View {
    let mixer: SampleMixer
    let meters: SampleMeters
    /// The mix of directions 3 and 1: the same lanes, resting on one sheet of
    /// glass instead of each floating on its own.
    var onSheet = false
    @ReducedMotion private var reduceMotion

    /// A lane's full length, which is also how far a drag covers its range.
    private var laneWidth: CGFloat { onSheet ? Lanes.width - 20 : Lanes.width }

    var body: some View {
        if onSheet {
            lanes
                .padding(10)
                .surface(in: .rect(cornerRadius: 34))
        } else {
            GlassEffectContainer(spacing: 2) { lanes }
        }
    }

    private var lanes: some View {
            VStack(spacing: onSheet ? 6 : Lanes.gap) {
                systemModule

                if mixer.showWaiting {
                    let notice = HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for audio access…")
                            .font(Lanes.font(12, .medium))
                    }
                    .frame(height: 30)
                    .frame(maxWidth: .infinity)
                    if onSheet { notice } else { notice.surface(in: .capsule) }
                }

                ForEach(mixer.pinned) { appLane($0, height: 48) }
                ForEach(mixer.regular) { appLane($0, height: 38) }
                if mixer.showHidden {
                    ForEach(mixer.hiddenApps) { appLane($0, height: 32).opacity(0.7) }
                }

                HStack(spacing: Lanes.gap) {
                    Button {
                        mixer.showHidden.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mixer.showHidden ? "eye.fill" : "eye.slash.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text(mixer.showHidden ? "Hide hidden apps" : "\(mixer.hiddenApps.count) hidden")
                                .font(Lanes.font(11, .medium))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .lanePiece(floating: !onSheet, in: .capsule)
                    Spacer()
                    GearMenu(mixer: mixer) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 12))
                            .frame(width: 28, height: 28)
                            .contentShape(.circle)
                    }
                    .lanePiece(floating: !onSheet, in: .circle)
                }
            }
        .frame(width: laneWidth)
        .motion(.snappy(duration: 0.3), reduced: reduceMotion, value: mixer.showHidden)
        .motion(.snappy(duration: 0.3), reduced: reduceMotion, value: mixer.pinned.map(\.id))
    }

    private func appLane(_ app: SampleApp, height: CGFloat) -> some View {
        AppLane(app: app, mixer: mixer, meters: meters, height: height, width: laneWidth, floating: !onSheet)
    }

    /// Output, input and sound effects share one piece of glass.
    private var systemModule: some View {
        @Bindable var mixer = mixer
        let inner = onSheet ? laneWidth : Lanes.width - 16
        let module = VStack(spacing: 6) {
            Lane(
                label: "Output volume", valueText: percent(mixer.outputLevel), position: $mixer.outputLevel,
                boostFrom: nil, color: Lanes.teal, muted: mixer.outputMuted, height: 48, width: inner,
                floating: false, history: { meters.outputHistory }
            ) {
                LaneGlyphButton(
                    symbol: speakerSymbol(level: mixer.outputLevel, muted: mixer.outputMuted), size: 16,
                    label: mixer.outputMuted ? "Unmute output" : "Mute output"
                ) { mixer.outputMuted.toggle() }
                endpointText("Output", devices: mixer.outputs, selection: $mixer.outputID)
                Spacer(minLength: 4)
                Text(mixer.outputMuted ? "Muted" : percent(mixer.outputLevel))
                    .font(Lanes.font(13).monospacedDigit())
                EQButton(title: "System output", eq: mixer.outputEQ, theme: Lanes.theme) { isOn in
                    LaneChip(symbol: "slider.vertical.3", lit: isOn)
                }
            }

            if mixer.showTrouble {
                HStack(spacing: 8) {
                    if mixer.retrying {
                        ProgressView().controlSize(.small)
                        Text("Trying again…").font(Lanes.font(12, .medium))
                        Spacer()
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                        Text("Software volume stopped responding")
                            .font(Lanes.font(12, .medium))
                        Spacer(minLength: 4)
                        Button("Try Again", action: mixer.retry)
                            .font(Lanes.font(12))
                            .buttonStyle(.glassProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .tint(Lanes.teal)
                    }
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
            }

            HStack(spacing: 6) {
                Lane(
                    label: "Input volume", valueText: percent(mixer.inputLevel), position: $mixer.inputLevel,
                    boostFrom: nil, color: Lanes.teal, muted: mixer.inputMuted, height: 40, width: (inner - 6) / 2,
                    floating: false, history: { meters.inputHistory }
                ) {
                    LaneGlyphButton(
                        symbol: mixer.inputMuted ? "mic.slash.fill" : "mic.fill", size: 13,
                        label: mixer.inputMuted ? "Unmute input" : "Mute input"
                    ) { mixer.inputMuted.toggle() }
                    endpointText("Input", devices: mixer.inputs, selection: $mixer.inputID, maxWidth: 122)
                    Spacer(minLength: 0)
                }
                Lane(
                    label: "Sound effects volume", valueText: percent(mixer.effectsLevel), position: $mixer.effectsLevel,
                    boostFrom: nil, color: Lanes.teal, muted: mixer.effectsMuted, height: 40, width: (inner - 6) / 2,
                    floating: false, history: { [] }
                ) {
                    LaneGlyphButton(
                        symbol: mixer.effectsMuted ? "bell.slash.fill" : "bell.fill", size: 13,
                        label: mixer.effectsMuted ? "Unmute sound effects" : "Mute sound effects"
                    ) { mixer.effectsMuted.toggle() }
                    endpointText("Sound Effects", devices: mixer.outputs, selection: $mixer.effectsID, maxWidth: 122)
                    Spacer(minLength: 0)
                }
            }
        }
        return Group {
            if onSheet {
                module.padding(.bottom, 4)
            } else {
                module.padding(8).surface(in: .rect(cornerRadius: 32))
            }
        }
    }

    private func endpointText(
        _ title: String, devices: [SampleDevice], selection: Binding<String>, maxWidth: CGFloat = 200
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(Lanes.font(12.5))
                .lineLimit(1)
            DeviceMenu(title: title, devices: devices, selection: selection) {
                HStack(spacing: 3) {
                    Text(devices.first { $0.id == selection.wrappedValue }?.name ?? "No device")
                        .font(Lanes.font(10, .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: maxWidth, alignment: .leading)
                .contentShape(.rect)
            }
        }
    }
}

// MARK: - App lane

private struct AppLane: View {
    @Bindable var app: SampleApp
    let mixer: SampleMixer
    let meters: SampleMeters
    let height: CGFloat
    let width: CGFloat
    let floating: Bool

    private var large: Bool { height > 44 }

    var body: some View {
        if app.excluded {
            HStack(spacing: 8) {
                AppIcon(app: app, size: large ? 28 : 24)
                    .saturation(0.2)
                    .opacity(0.7)
                Text(app.name)
                    .font(Lanes.font(13))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "phone.fill")
                    .font(.system(size: 10))
                Text("Left alone during calls")
                    .font(Lanes.font(11, .medium))
                    .lineLimit(1)
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .frame(width: 24)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(height: height)
            .excludedLane(floating: floating)
            .contentShape(.capsule)
            .appActions(app)
            .accessibilityElement(children: .combine)
        } else {
            Lane(
                label: "\(app.name) volume", valueText: app.percentText, position: app.position,
                boostFrom: BoostScale.unity, color: app.tint, muted: app.muted, height: height, width: width,
                floating: floating, history: { meters.history(of: app) }
            ) {
                Button { app.muted.toggle() } label: {
                    AppIcon(app: app, size: large ? 28 : 24)
                        .saturation(app.muted ? 0.15 : 1)
                        .opacity(app.muted ? 0.65 : 1)
                        .overlay(alignment: .bottomTrailing) {
                            if app.muted {
                                Image(systemName: "speaker.slash.circle.fill")
                                    .font(.system(size: 12))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .red)
                                    .offset(x: 3, y: 3)
                            } else if app.favourite {
                                Image(systemName: "star.circle.fill")
                                    .font(.system(size: 11))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .orange)
                                    .offset(x: 3, y: 3)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(app.muted ? "Unmute" : "Mute")
                .accessibilityLabel(app.muted ? "Unmute \(app.name)" : "Mute \(app.name)")

                VStack(alignment: .leading, spacing: 0) {
                    Text(app.name)
                        .font(Lanes.font(13))
                        .lineLimit(1)
                    if large {
                        Text(mixer.destination(of: app).name)
                            .font(Lanes.font(10, .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(app.muted ? "Muted" : app.percentText)
                    .font(Lanes.font(12.5).monospacedDigit())
                    .foregroundStyle(app.isBoosted && !app.muted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .padding(.horizontal, app.isBoosted && !app.muted ? 7 : 0)
                    .padding(.vertical, 2)
                    .background(app.isBoosted && !app.muted ? Lanes.theme.boost : .clear, in: .capsule)
                EQButton(title: app.name, eq: app.eq, theme: Lanes.theme) { isOn in
                    LaneChip(symbol: "slider.vertical.3", lit: isOn)
                }
                RouteMenu(app: app, mixer: mixer) {
                    LaneChip(symbol: mixer.destination(of: app).symbol, lit: app.routeID != nil)
                }
            }
            .appActions(app)
        }
    }
}

private extension View {
    /// A small piece next to the lanes: its own glass when the lanes float,
    /// a quiet fill when they rest on a sheet.
    @ViewBuilder func lanePiece(floating: Bool, in shape: some Shape) -> some View {
        if floating {
            surface(.regular.interactive(), in: shape)
        } else {
            background(Color.primary.opacity(0.08), in: shape)
        }
    }

    @ViewBuilder func excludedLane(floating: Bool) -> some View {
        if floating {
            surface(.clear, in: .capsule)
        } else {
            overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
    }
}

// MARK: - The lane itself

/// A capsule that is slider, meter and row at once. Dragging anywhere along
/// it changes the value by how far the pointer moves, so a click on the name
/// never makes the volume jump.
private struct Lane<Content: View>: View {
    let label: String
    let valueText: String
    @Binding var position: Double
    let boostFrom: Double?
    let color: Color
    let muted: Bool
    let height: CGFloat
    let width: CGFloat
    /// Its own piece of glass, or resting on a module's.
    let floating: Bool
    let history: () -> [Double]
    @ViewBuilder var content: () -> Content

    @ReducedMotion private var reduceMotion

    var body: some View {
        let slider = CustomSlider(
            label: label, valueText: valueText, position: $position,
            relativeTravel: width, minimumDistance: 2
        ) { interaction, size in
            let fill = size.width * position
            let unityX = boostFrom.map { size.width * $0 } ?? size.width
            ZStack(alignment: .leading) {
                if muted {
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: fill)
                } else {
                    Rectangle()
                        .fill(LinearGradient(
                            colors: [color.opacity(0.38), color.opacity(0.7)], startPoint: .leading, endPoint: .trailing
                        ))
                        .frame(width: min(fill, unityX))
                    if fill > unityX {
                        Rectangle()
                            .fill(LinearGradient(
                                colors: [color.opacity(0.7), Lanes.theme.boost.opacity(0.9)],
                                startPoint: .leading, endPoint: .trailing
                            ))
                            .frame(width: fill - unityX)
                            .offset(x: unityX)
                    }
                    LaneRipple(history: history, still: reduceMotion)
                        .frame(width: size.width, height: size.height)
                        .mask(alignment: .leading) { Rectangle().frame(width: fill) }
                }
                if boostFrom != nil {
                    // Two small notches where 100% is.
                    VStack {
                        Capsule().frame(width: 1.5, height: 5)
                        Spacer()
                        Capsule().frame(width: 1.5, height: 5)
                    }
                    .foregroundStyle(Color.primary.opacity(0.4))
                    .frame(height: size.height)
                    .offset(x: unityX - 0.75)
                }
                if fill > 16 && fill < size.width - 6 {
                    Capsule()
                        .fill(Color.white.opacity(interaction.active ? 0.95 : 0.7))
                        .frame(width: 3, height: size.height * 0.42)
                        .shadow(color: .black.opacity(0.25), radius: 1)
                        .offset(x: fill - 7)
                }
                HStack(spacing: 8, content: content)
                    .padding(.leading, 8)
                    .padding(.trailing, 7)
            }
            .frame(width: size.width, height: size.height, alignment: .leading)
            .clipShape(.capsule)
            .overlay(Capsule().strokeBorder(Lanes.teal, lineWidth: interaction.focused ? 2.5 : 0))
        }
        .frame(height: height)

        if floating {
            slider.surface(.regular.interactive(), in: .capsule)
        } else {
            slider.background(Color.primary.opacity(0.08), in: .capsule)
        }
    }
}

/// The sound inside a lane: the last two seconds as a ripple of bars. With
/// Reduce Motion it is a single quiet band that only changes length.
private struct LaneRipple: View {
    let history: () -> [Double]
    let still: Bool

    var body: some View {
        let values = history()
        Canvas { context, size in
            guard !values.isEmpty else { return }
            if still {
                let level = values.last ?? 0
                let band = CGRect(x: 0, y: size.height - 4, width: size.width * level, height: 4)
                context.fill(Path(band), with: .color(.white.opacity(0.5)))
                return
            }
            let step = size.width / Double(values.count)
            for (index, value) in values.enumerated() where value > 0.01 {
                let barHeight = max(2, value * size.height * 0.82)
                let rect = CGRect(
                    x: Double(index) * step + step * 0.25, y: (size.height - barHeight) / 2,
                    width: step * 0.5, height: barHeight
                )
                context.fill(Path(roundedRect: rect, cornerRadius: step * 0.25), with: .color(.white.opacity(0.3)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A round button resting on a lane.
private struct LaneChip: View {
    let symbol: String
    let lit: Bool

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(lit ? Color.black : Color.primary.opacity(0.8))
            .frame(width: 24, height: 24)
            .background(lit ? Color.white.opacity(0.92) : Color.primary.opacity(0.12), in: .circle)
            .contentShape(.circle)
    }
}

private struct LaneGlyphButton: View {
    let symbol: String
    let size: CGFloat
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(.rect)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: - HUD

/// One big lane.
struct LanesHUD: View {
    let mixer: SampleMixer

    var body: some View {
        let level = mixer.outputMuted ? 0 : mixer.outputLevel
        ZStack(alignment: .leading) {
            GeometryReader { geometry in
                Rectangle()
                    .fill(LinearGradient(
                        colors: [Lanes.teal.opacity(0.45), Lanes.teal.opacity(0.85)], startPoint: .leading, endPoint: .trailing
                    ))
                    .frame(width: geometry.size.width * level)
            }
            HStack(spacing: 10) {
                Image(systemName: speakerSymbol(level: mixer.outputLevel, muted: mixer.outputMuted))
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 30)
                    .contentTransition(.symbolEffect(.replace))
                Text(mixer.output.name)
                    .font(Lanes.font(13))
                    .lineLimit(1)
                Spacer()
                Text(mixer.outputMuted ? "Muted" : percent(mixer.outputLevel))
                    .font(Lanes.font(15, .bold).monospacedDigit())
            }
            .padding(.horizontal, 16)
        }
        .frame(width: 300, height: 58)
        .clipShape(.capsule)
        .surface(in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue(mixer.outputMuted ? "Muted" : percent(mixer.outputLevel))
    }
}

// MARK: - Icon and symbol

/// Three lanes, three colours, on pearl glass.
struct LanesIcon: View {
    var size: CGFloat = 256

    var body: some View {
        IconCanvas(size: size) {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.99, green: 0.99, blue: 1), Color(red: 0.84, green: 0.87, blue: 0.93)],
                    startPoint: .top, endPoint: .bottom
                )
                VStack(spacing: 62) {
                    lane(0.86, [Color(red: 1, green: 0.62, blue: 0.2), Color(red: 1, green: 0.3, blue: 0.4)])
                    lane(0.52, [Color(red: 0.2, green: 0.85, blue: 0.7), Color(red: 0.1, green: 0.65, blue: 0.85)])
                    lane(0.7, [Color(red: 0.5, green: 0.45, blue: 1), Color(red: 0.75, green: 0.3, blue: 0.95)])
                }
                IconSheen(strength: 0.5)
            }
        }
    }

    private func lane(_ value: Double, _ colors: [Color]) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color(red: 0.1, green: 0.15, blue: 0.3).opacity(0.1))
            Capsule()
                .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                .overlay(
                    Capsule()
                        .fill(LinearGradient(colors: [.white.opacity(0.45), .clear], startPoint: .top, endPoint: .center))
                        .padding(10)
                )
                .frame(width: 720 * value)
                .shadow(color: colors[1].opacity(0.45), radius: 22, y: 14)
        }
        .frame(width: 720, height: 164)
    }
}

/// Three lanes at menu-bar size. The middle one follows the output volume.
struct LanesSymbol: View {
    var level = 0.7
    var muted = false

    var body: some View {
        SymbolCanvas(muted: muted) {
            VStack(alignment: .leading, spacing: 2.3) {
                lane(0.82)
                lane(muted ? 0 : level)
                lane(0.45)
            }
        }
    }

    private func lane(_ value: Double) -> some View {
        ZStack(alignment: .leading) {
            Capsule().opacity(0.4)
            Capsule().frame(width: max(3.4, 17 * value))
        }
        .frame(width: 17, height: 3.4)
    }
}
