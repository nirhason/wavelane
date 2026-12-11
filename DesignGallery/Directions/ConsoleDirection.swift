import SwiftUI

// Direction 2, "Console": a mixing desk. Every app is a vertical channel
// strip with a fader and an LED meter; the system devices are the master
// section on the left; messages appear on a small display along the top.
// Dense, wide, monospaced, amber.

enum Console {
    static let amber = Color(red: 1, green: 0.7, blue: 0.2)
    static let theme = Theme(accent: amber, boost: Color(red: 1, green: 0.42, blue: 0.2), design: .monospaced)
    static let stripWidth: CGFloat = 50
    static let faderHeight: CGFloat = 150

    static func label(_ size: CGFloat = 8.5, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

struct ConsolePanel: View {
    let mixer: SampleMixer
    let meters: SampleMeters
    @ReducedMotion private var reduceMotion

    var body: some View {
        @Bindable var mixer = mixer
        VStack(spacing: 10) {
            ConsoleDisplay(mixer: mixer)

            HStack(alignment: .top, spacing: 4) {
                // Master section.
                HStack(spacing: 2) {
                    ConsoleMasterStrip(
                        title: "OUT", symbol: speakerSymbol(level: mixer.outputLevel, muted: mixer.outputMuted),
                        devices: mixer.outputs, selection: $mixer.outputID,
                        level: $mixer.outputLevel, muted: $mixer.outputMuted,
                        meter: { meters.output }, eq: mixer.outputEQ, warning: mixer.showTrouble
                    )
                    ConsoleMasterStrip(
                        title: "IN", symbol: mixer.inputMuted ? "mic.slash.fill" : "mic.fill",
                        devices: mixer.inputs, selection: $mixer.inputID,
                        level: $mixer.inputLevel, muted: $mixer.inputMuted,
                        meter: { meters.input }, eq: nil, warning: false
                    )
                    ConsoleMasterStrip(
                        title: "SFX", symbol: mixer.effectsMuted ? "bell.slash.fill" : "bell.fill",
                        devices: mixer.outputs, selection: $mixer.effectsID,
                        level: $mixer.effectsLevel, muted: $mixer.effectsMuted,
                        meter: { 0 }, eq: nil, warning: false
                    )
                }
                .padding(3)
                .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 12))

                HStack(spacing: 2) {
                    ForEach(mixer.pinned) { ConsoleAppStrip(app: $0, mixer: mixer, meters: meters) }
                    if !mixer.pinned.isEmpty && !mixer.regular.isEmpty {
                        Rectangle()
                            .fill(Color.primary.opacity(0.15))
                            .frame(width: 1)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 2)
                    }
                    ForEach(mixer.regular) { ConsoleAppStrip(app: $0, mixer: mixer, meters: meters) }
                    if mixer.showHidden {
                        ForEach(mixer.hiddenApps) { ConsoleAppStrip(app: $0, mixer: mixer, meters: meters).opacity(0.55) }
                    }
                    hiddenToggle
                }
                .padding(3)
            }
            .fixedSize()
        }
        .padding(12)
        .surface(in: .rect(cornerRadius: 22))
        .motion(.snappy(duration: 0.25), reduced: reduceMotion, value: mixer.showHidden)
    }

    private var hiddenToggle: some View {
        Button {
            mixer.showHidden.toggle()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: mixer.showHidden ? "eye.fill" : "eye.slash.fill")
                    .font(.system(size: 10))
                Text(mixer.showHidden ? "HIDE" : "+\(mixer.hiddenApps.count)")
                    .font(Console.label(9, .bold))
            }
            .foregroundStyle(.secondary)
            .frame(width: 26)
            .frame(maxHeight: .infinity)
            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(mixer.showHidden ? "Hide hidden apps" : "Show \(mixer.hiddenApps.count) hidden apps")
        .accessibilityLabel(mixer.showHidden ? "Hide hidden apps" : "Show hidden apps")
    }
}

// MARK: - Display

/// The strip of "display" along the top: where the console talks.
private struct ConsoleDisplay: View {
    let mixer: SampleMixer

    var body: some View {
        HStack(spacing: 10) {
            if mixer.showTrouble {
                HStack(spacing: 6) {
                    if mixer.retrying {
                        ProgressView().controlSize(.mini).tint(Console.amber)
                        Text("Trying again…")
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("Software volume stopped responding")
                        Button(action: mixer.retry) {
                            Text("TRY AGAIN")
                                .font(Console.label(9, .bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Console.amber, in: .rect(cornerRadius: 4))
                                .foregroundStyle(.black)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("OUT  \(mixer.output.name)  \(mixer.outputMuted ? "MUTED" : percent(mixer.outputLevel))")
            }
            if mixer.showWaiting {
                Text("│").opacity(0.4)
                ProgressView().controlSize(.mini).tint(Console.amber)
                Text("Waiting for audio access…")
            }
            Spacer(minLength: 8)
            GearMenu(mixer: mixer) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11))
                    .frame(width: 20, height: 20)
                    .contentShape(.rect)
            }
        }
        .font(Console.label(10, .medium))
        .foregroundStyle(Console.amber)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.72), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.08)))
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Strips

private struct ConsoleMasterStrip: View {
    let title: String
    let symbol: String
    let devices: [SampleDevice]
    @Binding var selection: String
    @Binding var level: Double
    @Binding var muted: Bool
    let meter: () -> Double
    let eq: SampleEQ?
    let warning: Bool

    var body: some View {
        let device = devices.first { $0.id == selection }
        VStack(spacing: 5) {
            DeviceMenu(title: title, devices: devices, selection: $selection) {
                ConsoleTag(text: device?.short ?? "—", lit: false)
            }
            .help(device?.name ?? "")
            if let eq {
                EQButton(title: "System output", eq: eq, theme: Console.theme, arrowEdge: .bottom) { isOn in
                    ConsoleTag(text: "EQ", lit: isOn)
                }
            } else {
                ConsoleTag(text: "EQ", lit: false).hidden()
            }
            HStack(spacing: 4) {
                ConsoleFader(
                    label: "\(title) volume", valueText: percent(level), position: $level,
                    boostFrom: nil, master: true, muted: muted
                )
                LEDColumn(level: meter)
                    .frame(width: 6)
            }
            .frame(height: Console.faderHeight)
            Text("\(Int((level * 100).rounded()))")
                .font(Console.label(11, .semibold))
                .foregroundStyle(warning ? Console.theme.boost : .primary)
            ConsoleMuteButton(muted: $muted, name: title)
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(height: 24)
                .foregroundStyle(warning ? AnyShapeStyle(Console.amber) : AnyShapeStyle(.primary))
            Text(title)
                .font(Console.label(9, .bold))
        }
        .frame(width: Console.stripWidth)
        .padding(.vertical, 6)
    }
}

private struct ConsoleAppStrip: View {
    @Bindable var app: SampleApp
    let mixer: SampleMixer
    let meters: SampleMeters

    var body: some View {
        VStack(spacing: 5) {
            if app.excluded {
                ConsoleTag(text: "CALL", lit: false)
                ConsoleTag(text: "EQ", lit: false).hidden()
                // No fader: this strip is left alone on purpose.
                VStack(spacing: 6) {
                    Capsule()
                        .fill(Color.primary.opacity(0.1))
                        .frame(width: 4)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Capsule()
                        .fill(Color.primary.opacity(0.1))
                        .frame(width: 4)
                }
                .frame(height: Console.faderHeight)
                .help("Excluded: left alone during calls")
                Text("—").font(Console.label(11, .semibold)).foregroundStyle(.secondary)
                ConsoleTag(text: "M", lit: false).opacity(0.3)
            } else {
                RouteMenu(app: app, mixer: mixer) {
                    ConsoleTag(text: mixer.route(of: app)?.short ?? "SYS", lit: app.routeID != nil)
                }
                EQButton(title: app.name, eq: app.eq, theme: Console.theme, arrowEdge: .bottom) { isOn in
                    ConsoleTag(text: "EQ", lit: isOn)
                }
                HStack(spacing: 4) {
                    ConsoleFader(
                        label: "\(app.name) volume", valueText: app.percentText, position: app.position,
                        boostFrom: BoostScale.unity, master: false, muted: app.muted
                    )
                    LEDColumn(level: { meters.level(of: app) }, peak: { meters.peak(of: app) })
                        .frame(width: 6)
                }
                .frame(height: Console.faderHeight)
                Text("\(Int((app.volume * 100).rounded()))")
                    .font(Console.label(11, .semibold))
                    .foregroundStyle(app.isBoosted ? Console.theme.boost : .primary)
                ConsoleMuteButton(muted: $app.muted, name: app.name)
            }
            AppIcon(app: app, size: 24)
                .saturation(app.muted || app.excluded ? 0.2 : 1)
                .opacity(app.muted || app.excluded ? 0.6 : 1)
                .overlay(alignment: .topTrailing) {
                    if app.favourite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(Console.amber)
                            .offset(x: 5, y: -3)
                    }
                }
            Text(app.name)
                .font(.system(size: 9, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: Console.stripWidth - 4)
        }
        .frame(width: Console.stripWidth)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 9))
        .contentShape(.rect)
        .appActions(app)
        .help(app.name)
    }
}

/// A small lettered key: lit when its function is on.
private struct ConsoleTag: View {
    let text: String
    let lit: Bool
    var litColor = Console.amber

    var body: some View {
        Text(text)
            .font(Console.label(8.5, .bold))
            .lineLimit(1)
            .foregroundStyle(lit ? Color.black : Color.primary.opacity(0.75))
            .frame(width: 40, height: 16)
            .background(lit ? litColor : Color.primary.opacity(0.1), in: .rect(cornerRadius: 4))
            .contentShape(.rect)
    }
}

private struct ConsoleMuteButton: View {
    @Binding var muted: Bool
    let name: String

    var body: some View {
        Button { muted.toggle() } label: {
            ConsoleTag(text: "MUTE", lit: muted, litColor: Color(red: 1, green: 0.3, blue: 0.25))
        }
        .buttonStyle(.plain)
        .help(muted ? "Unmute" : "Mute")
        .accessibilityLabel(muted ? "Unmute \(name)" : "Mute \(name)")
    }
}

// MARK: - Fader and meter

private struct ConsoleFader: View {
    let label: String
    let valueText: String
    @Binding var position: Double
    let boostFrom: Double?
    let master: Bool
    let muted: Bool

    private let cap = CGSize(width: 24, height: 14)

    var body: some View {
        CustomSlider(
            label: label, valueText: valueText, position: $position, axis: .vertical, inset: cap.height / 2
        ) { interaction, size in
            let travel = size.height - cap.height
            let y = cap.height / 2 + travel * (1 - position)
            let unityY = boostFrom.map { cap.height / 2 + travel * (1 - $0) }
            ZStack(alignment: .top) {
                // Scale: a tick every tenth of the travel, a longer one at 100%.
                Canvas { context, canvas in
                    for step in 0...10 {
                        let tickY = cap.height / 2 + travel * (1 - Double(step) / 10)
                        let rect = CGRect(x: 0, y: tickY - 0.5, width: canvas.width, height: 1)
                        context.fill(Path(rect), with: .color(.primary.opacity(0.14)))
                    }
                    if let unityY {
                        let rect = CGRect(x: 0, y: unityY - 1, width: canvas.width, height: 2)
                        context.fill(Path(rect), with: .color(.primary.opacity(0.5)))
                    }
                }
                Capsule()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: 5, height: size.height - 6)
                    .offset(y: 3)
                if let unityY {
                    // The boost zone, above 100%.
                    Capsule()
                        .fill(Console.theme.boost.opacity(0.75))
                        .frame(width: 5, height: unityY - 3)
                        .offset(y: 3)
                }
                Capsule()
                    .fill(muted ? Color.gray : (master ? Color.white : Console.amber))
                    .frame(width: 2, height: max(0, size.height - 3 - y))
                    .offset(y: y)
                RoundedRectangle(cornerRadius: 3.5)
                    .fill(LinearGradient(
                        colors: master
                            ? [Color(white: 0.98), Color(white: 0.72), Color(white: 0.9)]
                            : [Color(white: 0.5), Color(white: 0.22), Color(white: 0.36)],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .overlay(
                        Rectangle()
                            .fill(master ? Color.red : Console.amber)
                            .frame(height: 2)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 3.5).strokeBorder(Color.black.opacity(0.35), lineWidth: 0.5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Console.amber, lineWidth: interaction.focused ? 2 : 0)
                            .padding(-2.5)
                    )
                    .frame(width: cap.width, height: cap.height)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1.5)
                    .scaleEffect(interaction.dragging ? 1.08 : 1)
                    .offset(y: y - cap.height / 2)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
        }
        .frame(width: 28)
    }
}

/// A column of LEDs: green, then yellow, then red at the top.
struct LEDColumn: View {
    let level: () -> Double
    var peak: (() -> Double)?
    var segments = 20

    var body: some View {
        LevelReader(level: level) { value in
            let held = peak?() ?? 0
            Canvas { context, size in
                let gap = 1.5
                let height = (size.height - gap * Double(segments - 1)) / Double(segments)
                for index in 0..<segments {
                    let threshold = (Double(index) + 0.5) / Double(segments)
                    let color: Color = index >= segments - 2 ? .red : index >= segments - 6 ? .yellow : .green
                    let y = size.height - Double(index + 1) * height - Double(index) * gap
                    let rect = CGRect(x: 0, y: y, width: size.width, height: height)
                    let isPeak = held > 0.02 && abs(held - threshold) <= 0.5 / Double(segments)
                    let lit = value >= threshold || isPeak
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 1),
                        with: .color(lit ? color : Color.primary.opacity(0.12))
                    )
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - HUD

/// A row of sixteen LEDs, one per key press, and the number.
struct ConsoleHUD: View {
    let mixer: SampleMixer

    var body: some View {
        let level = mixer.outputMuted ? 0 : mixer.outputLevel
        HStack(spacing: 12) {
            Image(systemName: speakerSymbol(level: mixer.outputLevel, muted: mixer.outputMuted))
                .font(.system(size: 16, weight: .medium))
                .frame(width: 24)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 6) {
                Text(mixer.output.name.uppercased())
                    .font(Console.label(9, .bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 2) {
                    ForEach(0..<16, id: \.self) { index in
                        let fill = min(1, max(0, level * 16 - Double(index)))
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(index >= 14 ? Console.theme.boost : Console.amber)
                            .opacity(0.16 + 0.84 * fill)
                            .frame(width: 8, height: 12)
                    }
                }
            }
            Text(mixer.outputMuted ? "M" : "\(Int((mixer.outputLevel * 100).rounded()))")
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(width: 280, height: 62)
        .surface(in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue(mixer.outputMuted ? "Muted" : percent(mixer.outputLevel))
    }
}

// MARK: - Icon and symbol

/// Three faders on a dark desk.
struct ConsoleIcon: View {
    var size: CGFloat = 256

    var body: some View {
        IconCanvas(size: size) {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.3, green: 0.31, blue: 0.35), Color(red: 0.11, green: 0.11, blue: 0.13)],
                    startPoint: .top, endPoint: .bottom
                )
                HStack(spacing: 126) {
                    fader(0.68)
                    fader(0.36)
                    fader(0.84)
                }
                IconSheen(strength: 0.18)
            }
        }
    }

    private func fader(_ value: Double) -> some View {
        let travel = 520.0
        return ZStack(alignment: .bottom) {
            Capsule()
                .fill(Color.black.opacity(0.6))
                .frame(width: 44, height: travel + 120)
            Capsule()
                .fill(LinearGradient(colors: [Console.amber, Console.theme.boost], startPoint: .top, endPoint: .bottom))
                .frame(width: 44, height: travel * value + 60)
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(white: 1), Color(white: 0.74), Color(white: 0.92)],
                    startPoint: .top, endPoint: .bottom
                ))
                .overlay(Rectangle().fill(Color(white: 0.2)).frame(height: 14))
                .frame(width: 168, height: 120)
                .shadow(color: .black.opacity(0.55), radius: 18, y: 14)
                .offset(y: -travel * value)
        }
    }
}

/// Three faders at menu-bar size. The middle one follows the output volume.
struct ConsoleSymbol: View {
    var level = 0.7
    var muted = false

    var body: some View {
        SymbolCanvas(muted: muted) {
            HStack(spacing: 2.6) {
                fader(0.62)
                fader(muted ? 0 : level)
                fader(0.3)
            }
        }
    }

    private func fader(_ value: Double) -> some View {
        let travel = 11.0
        return ZStack(alignment: .bottom) {
            Capsule()
                .frame(width: 1.4, height: 15)
                .opacity(0.55)
            RoundedRectangle(cornerRadius: 1.2)
                .frame(width: 5, height: 3.6)
                .offset(y: -travel * value - 0.2)
        }
        .frame(width: 5, height: 15)
    }
}
