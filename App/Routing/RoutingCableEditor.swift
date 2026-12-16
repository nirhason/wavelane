import AudioEngine
import SwiftUI

/// Where everything in the cable editor stands. Pure.
struct CableLayout {
    static let cardWidth: CGFloat = 268
    static let gap: CGFloat = 12
    static let deviceHeader: CGFloat = 46
    static let channelRow: CGFloat = 34
    static let port: CGFloat = 16
    /// A card as drawn has room for three ports; an interface with more
    /// inputs gets a taller one.
    static let cardHeight: CGFloat = 64
    static let portSpacing: CGFloat = 21

    private(set) var tops: [CGFloat] = []
    private(set) var heights: [CGFloat] = []
    private let counts: [Int]
    let deviceHeight: CGFloat

    init(sourceChannels: [Int], deviceChannels: Int) {
        counts = sourceChannels
        var top: CGFloat = 0
        for count in sourceChannels {
            let height = max(Self.cardHeight, CGFloat(count) * Self.portSpacing)
            tops.append(top)
            heights.append(height)
            top += height + Self.gap
        }
        deviceHeight = Self.deviceHeader + Self.channelRow * CGFloat(deviceChannels) + 8
    }

    var height: CGFloat { max(deviceHeight, (tops.last ?? 0) + (heights.last ?? 0)) }

    func sourcePort(_ index: Int, channel: Int) -> CGFloat {
        tops[index] + heights[index] * (CGFloat(channel) + 0.5) / CGFloat(max(1, counts[index]))
    }

    func devicePort(_ channel: Int) -> CGFloat { Self.deviceHeader + Self.channelRow * (CGFloat(channel) + 0.5) }
}

private struct Cable: Hashable {
    let fromY: CGFloat
    let toY: CGFloat
    let muted: Bool
}

/// Sources on the left, the device's channels on the right, a cable for
/// every connection. Click a port, then the port to connect it to.
struct RoutingCableEditor: View {
    let routing: RoutingModel
    let device: VirtualDevice

    var body: some View {
        let layout = CableLayout(sourceChannels: device.sources.map(\.channels), deviceChannels: device.channels)
        // Worked out here, in the body, so that a change to any link redraws.
        let cables: [Cable] = device.sources.enumerated().flatMap { index, source in
            source.links.sorted { ($0.from, $0.to) < ($1.from, $1.to) }.map { link in
                Cable(
                    fromY: layout.sourcePort(index, channel: link.from), toY: layout.devicePort(link.to),
                    muted: source.muted
                )
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            RoutingCaption(title: "Sources and channels", symbol: "arrow.down.forward.circle") {
                AddSourceMenu(routing: routing, device: device)
            }
            GeometryReader { geometry in
                let rightX = geometry.size.width - CableLayout.cardWidth
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        for cable in cables { draw(cable, to: rightX, in: context) }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                    ForEach(Array(device.sources.enumerated()), id: \.element.id) { index, source in
                        CableSourceCard(routing: routing, device: device, source: source)
                            .frame(width: CableLayout.cardWidth, height: layout.heights[index])
                            .offset(y: layout.tops[index])
                    }
                    CableDeviceCard(routing: routing, device: device)
                        .frame(width: CableLayout.cardWidth, height: layout.deviceHeight)
                        .offset(x: rightX)

                    ForEach(Array(device.sources.enumerated()), id: \.element.id) { index, source in
                        let names = RoutingWords.channelNames(source.channels)
                        ForEach(names.indices, id: \.self) { channel in
                            let port = RoutePort.source(id: source.id, channel: channel)
                            PortButton(
                                connected: source.links.contains { $0.from == channel },
                                armed: routing.armed == port, label: "\(source.name), \(names[channel])"
                            ) { routing.click(port, in: device.id) }
                            .position(x: CableLayout.cardWidth, y: layout.sourcePort(index, channel: channel))
                        }
                    }
                    ForEach(0..<device.channels, id: \.self) { channel in
                        let port = RoutePort.device(channel: channel)
                        PortButton(
                            connected: device.sources.contains { $0.links.contains { $0.to == channel } },
                            armed: routing.armed == port, label: "\(device.name), channel \(channel + 1)"
                        ) { routing.click(port, in: device.id) }
                        .position(x: rightX, y: layout.devicePort(channel))
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
            .frame(height: layout.height)
            .frame(maxWidth: 780)

            Text(routing.armed == nil
                ? "Click a port, then the port on the other side, to connect them. The same two clicks disconnect."
                : "Now click a port on the other side.")
                .font(.system(size: 11))
                .foregroundStyle(routing.armed == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Clear.accent))
        }
        .onExitCommand { routing.armed = nil }
    }

    private func draw(_ cable: Cable, to rightX: CGFloat, in context: GraphicsContext) {
        let start = CGPoint(x: CableLayout.cardWidth + CableLayout.port / 2, y: cable.fromY)
        let end = CGPoint(x: rightX - CableLayout.port / 2, y: cable.toY)
        let bend = (end.x - start.x) * 0.5
        var path = Path()
        path.move(to: start)
        path.addCurve(
            to: end, control1: CGPoint(x: start.x + bend, y: start.y), control2: CGPoint(x: end.x - bend, y: end.y)
        )
        context.stroke(
            path, with: .color(cable.muted ? Color.secondary.opacity(0.5) : Clear.accent.opacity(0.9)),
            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: cable.muted ? [5, 5] : [])
        )
    }
}

private struct CableSourceCard: View {
    let routing: RoutingModel
    let device: VirtualDevice
    let source: RoutingSource

    var body: some View {
        HStack(spacing: 9) {
            SourceIcon(source: source, transport: routing.mixer.device(source.reference)?.transport, size: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(source.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    SourceMute(routing: routing, device: device, source: source)
                    SourceSlider(routing: routing, device: device, source: source)
                }
            }
            // Channel names, each level with its port on the card's edge.
            VStack(spacing: 0) {
                ForEach(RoutingWords.channelNames(source.channels), id: \.self) { name in
                    Text(name)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 14)
            .padding(.trailing, 6)
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(CableCard())
        .contextMenu {
            Button("Remove \(source.name)") { routing.removeSource(source.id, of: device.id) }
        }
    }
}

private struct CableCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09)))
    }
}

private struct CableDeviceCard: View {
    let routing: RoutingModel
    let device: VirtualDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Clear.accent, in: .rect(cornerRadius: 6))
                Text(device.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Text("\(device.channels) ch")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: CableLayout.deviceHeader)
            ForEach(0..<device.channels, id: \.self) { channel in
                HStack(spacing: 8) {
                    Text("\(channel + 1)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, alignment: .trailing)
                    ChannelMeter { routing.level(ofChannel: channel, of: device) }
                }
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .frame(height: CableLayout.channelRow)
            }
            Spacer(minLength: 0)
        }
        .modifier(CableCard())
    }
}

/// A thin horizontal meter for one of the device's channels.
private struct ChannelMeter: View {
    let meter: () -> MeterReading

    var body: some View {
        MeterReader(meter: meter) { reading in
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule()
                        .fill(reading.limited ? Clear.clipping : Color.primary.opacity(0.6))
                        .frame(width: geometry.size.width * reading.position)
                }
            }
            .frame(height: 3)
        }
        .accessibilityHidden(true)
    }
}

private struct PortButton: View {
    let connected: Bool
    let armed: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(connected ? Clear.accent : Color(nsColor: .windowBackgroundColor))
                .overlay(Circle().strokeBorder(connected || armed ? Clear.accent : Color.primary.opacity(0.4), lineWidth: 2))
                .overlay(Circle().stroke(Clear.accent.opacity(armed ? 0.4 : 0), lineWidth: 5).padding(-5))
                .frame(width: CableLayout.port, height: CableLayout.port)
                .contentShape(Circle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .help(armed ? "Click the port on the other side" : label)
        .accessibilityLabel(label)
        .accessibilityValue(armed ? "Selected" : (connected ? "Connected" : "Not connected"))
    }
}
