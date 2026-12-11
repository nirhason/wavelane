import SwiftUI

/// The gallery window: one direction at a time, shown whole. The panel hangs
/// on the left over whatever backdrop is chosen; the HUD, the app icon and the
/// menu-bar symbol are on the right.
struct GalleryView: View {
    let state: GalleryState
    let mixer: SampleMixer
    let meters: SampleMeters
    var onShowFullIcon: () -> Void = {}
    var onShowRouting: () -> Void = {}

    var body: some View {
        ZStack(alignment: .top) {
            BackdropView(backdrop: state.backdrop)
            VStack(spacing: 0) {
                ControlBar(state: state, mixer: mixer)
                    .padding(.top, 10)
                    .padding(.horizontal, 12)
                HStack(alignment: .top, spacing: 24) {
                    DirectionPanel(direction: state.direction, mixer: mixer, meters: meters)
                        .frame(maxWidth: .infinity, alignment: .top)
                    VStack(spacing: 18) {
                        Button(action: onShowRouting) {
                            Label("חלון החיבורים (התקנים וירטואליים)", systemImage: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 12, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 22)
                        }
                        .buttonStyle(.glass)
                        .help("פותח את חלון החיבורים בעיצוב Clear. ‎⌘R")
                        HUDStage(direction: state.direction, mixer: mixer)
                        Showcase(direction: state.direction, mixer: mixer, onShowFullIcon: onShowFullIcon)
                    }
                    .frame(width: 400)
                }
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 24)
                Spacer(minLength: 0)
            }
        }
        .ignoresSafeArea()
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.simulateReduceMotion, state.reduceMotion)
        .environment(\.simulateReduceTransparency, state.reduceTransparency)
        .onChange(of: state.appearance, initial: true) { _, choice in
            NSApp.appearance = choice.appearance
        }
    }
}

// MARK: - Backdrop

private struct BackdropView: View {
    let backdrop: Backdrop

    var body: some View {
        switch backdrop {
        case .desktop:
            Color.clear
        case .light:
            LinearGradient(colors: [Color(white: 0.97), Color(white: 0.86)], startPoint: .top, endPoint: .bottom)
        case .dark:
            LinearGradient(colors: [Color(white: 0.16), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
        case .vivid:
            // A busy, colourful picture: the hardest thing to put glass over.
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.98, green: 0.45, blue: 0.25), Color(red: 0.85, green: 0.2, blue: 0.55), Color(red: 0.2, green: 0.25, blue: 0.8)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                Canvas { context, size in
                    let colors: [Color] = [.yellow, .cyan, .white, .mint, .pink, .indigo]
                    for index in 0..<26 {
                        let t = Double(index)
                        let x = (sin(t * 12.9898) * 43758.5453).truncatingRemainder(dividingBy: 1).magnitude * size.width
                        let y = (sin(t * 78.233) * 12543.123).truncatingRemainder(dividingBy: 1).magnitude * size.height
                        let radius = 40 + (sin(t * 3.7) + 1) * 70
                        let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                        context.fill(Path(ellipseIn: rect), with: .color(colors[index % colors.count].opacity(0.5)))
                    }
                }
                .blur(radius: 18)
                // Hard edges too: lines of dark and light "text".
                Canvas { context, size in
                    for index in 0..<16 {
                        let y = size.height * (Double(index) + 0.5) / 16
                        let width = size.width * (0.35 + 0.6 * (sin(Double(index) * 2.3) + 1) / 2)
                        let bar = CGRect(x: 30, y: y, width: width, height: 5)
                        context.fill(
                            Path(roundedRect: bar, cornerRadius: 2.5),
                            with: .color(index.isMultiple(of: 3) ? .white.opacity(0.55) : .black.opacity(0.4))
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Control bar

private struct ControlBar: View {
    @Bindable var state: GalleryState
    @Bindable var mixer: SampleMixer

    var body: some View {
        HStack(spacing: 8) {
            // Room for the window's close, minimise and zoom buttons.
            Color.clear.frame(width: 58, height: 1)

            Picker("כיוון", selection: $state.direction) {
                ForEach(Direction.allCases) { direction in
                    Text(direction == .lanesOnSheet ? "3+1 · שילוב" : "\(direction.rawValue) · \(direction.name)").tag(direction)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("⌘1 עד ⌘5")

            Spacer(minLength: 8)

            Picker("מראה", selection: $state.appearance) {
                ForEach(AppearanceChoice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Picker("רקע", selection: $state.backdrop) {
                ForEach(Backdrop.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()

            Menu("מצבים") {
                Toggle("שורה בתקלה (Try Again)", isOn: $mixer.showTrouble)
                Toggle("הודעת המתנה להרשאה", isOn: $mixer.showWaiting)
                Toggle("הצג אפליקציות מוסתרות", isOn: $mixer.showHidden)
                Divider()
                Toggle("הדמיית \"הפחת שקיפות\"", isOn: $state.reduceTransparency)
                Toggle("הדמיית \"הפחת תנועה\"", isOn: $state.reduceMotion)
            }
            .fixedSize()

            Toggle("שורת התפריטים", isOn: $state.showInMenuBar)
                .toggleStyle(.button)
                .help("מציג את הסמל של הכיוון בשורת התפריטים האמיתית. לחיצה עליו פותחת את החלונית מתחתיו.")
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .surface(in: .capsule)
    }
}

// MARK: - HUD

private struct HUDStage: View {
    let direction: Direction
    let mixer: SampleMixer

    var body: some View {
        VStack(spacing: 14) {
            StageLabel(text: "חלונית מקשי עוצמת הקול")
            DirectionHUD(direction: direction, mixer: mixer)
                .frame(height: 128)
            HStack(spacing: 8) {
                keyButton("speaker.minus.fill", "Volume down") { mixer.pressVolumeKey(up: false) }
                keyButton("speaker.slash.fill", "Mute") { mixer.pressMuteKey() }
                keyButton("speaker.plus.fill", "Volume up") { mixer.pressVolumeKey(up: true) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func keyButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 34, height: 20)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// A small caption that stays readable over any desktop.
private struct StageLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .surface(in: .capsule)
    }
}

// MARK: - Icon and symbol

private struct Showcase: View {
    let direction: Direction
    let mixer: SampleMixer
    let onShowFullIcon: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(direction.name)
                    .font(.system(size: 20, weight: .bold))
                Spacer()
                hebrew(direction.tagline, size: 12, color: .secondary)
            }

            title("אייקון האפליקציה")
            HStack(alignment: .bottom, spacing: 18) {
                Button(action: onShowFullIcon) {
                    DirectionIcon(direction: direction, size: 168)
                        .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                }
                .buttonStyle(.plain)
                .help("לחיצה פותחת את האייקון בגודל מלא, 1024 פיקסלים")
                .accessibilityLabel("\(direction.name) app icon, open at full size")

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .bottom, spacing: 12) {
                        sized(64)
                        sized(32)
                        sized(16)
                    }
                    HStack(spacing: 0) {
                        DirectionIcon(direction: direction, size: 32)
                            .padding(8)
                            .background(Color.white)
                        DirectionIcon(direction: direction, size: 32)
                            .padding(8)
                            .background(Color(white: 0.1))
                    }
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15)))
                    Text("32 px על בהיר ועל כהה")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            title("הסמל בשורת התפריטים")
            Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("רגיל").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text("מושתק").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                GridRow {
                    MockMenuBar(direction: direction, level: mixer.outputLevel, muted: false, dark: false)
                    MockMenuBar(direction: direction, level: mixer.outputLevel, muted: true, dark: false)
                }
                GridRow {
                    MockMenuBar(direction: direction, level: mixer.outputLevel, muted: false, dark: true)
                    MockMenuBar(direction: direction, level: mixer.outputLevel, muted: true, dark: true)
                }
            }

            Divider()
            hebrew(direction.notes, size: 12, color: .primary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func hebrew(_ text: String, size: CGFloat, color: Color) -> some View {
        Text(text)
            .font(.system(size: size))
            .foregroundStyle(color)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.layoutDirection, .rightToLeft)
    }

    private func sized(_ size: CGFloat) -> some View {
        VStack(spacing: 4) {
            DirectionIcon(direction: direction, size: size)
            Text("\(Int(size))")
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// A stretch of menu bar at its real height, with the symbol among the usual
/// neighbours so its weight can be compared.
private struct MockMenuBar: View {
    let direction: Direction
    let level: Double
    let muted: Bool
    let dark: Bool

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: "wifi")
            DirectionSymbol(direction: direction, level: level, muted: muted)
            Image(systemName: "battery.75percent")
            Text("07:47")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(dark ? Color.white : Color.black)
        .frame(height: 24)
        .frame(maxWidth: .infinity)
        .background(dark ? Color(white: 0.13) : Color(white: 0.92))
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Menu bar, \(dark ? "dark" : "light"), \(muted ? "muted" : "normal")")
    }
}
