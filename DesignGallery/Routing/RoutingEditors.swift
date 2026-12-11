import SwiftUI

// Three ways to edit what feeds a virtual device. They show the same device
// and change the same connections, so they can be compared side by side:
//  - List: each source is a row, as in the menu-bar panel. No channels to
//    think about unless a row's destination is changed.
//  - Cables: sources on the left, the device's channels on the right, a cable
//    for every connection. Click a port, then the port to connect it to.
//  - Matrix: a grid of source channels against device channels. Exact, and
//    it stays tidy with many channels.

// MARK: - List

struct RoutingListEditor: View {
    let routing: SampleRouting
    @Bindable var device: SampleVirtualDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoutingCaption(title: "Sources", symbol: "arrow.down.forward.circle") {
                AddSourceMenu(routing: routing, device: device)
            }
            if device.sources.isEmpty {
                Text("Nothing feeds this device yet. Add an app or an input.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            ForEach(device.sources) { source in
                HStack(spacing: 10) {
                    SourceIcon(source: source)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(source.name)
                            .font(.system(size: 13))
                            .lineLimit(1)
                        Text(source.kind)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 168, alignment: .leading)
                    DestinationMenu(source: source, device: device)
                    RoutingMuteButton(muted: Bindable(source).muted, name: source.name)
                    ClearSlider(
                        label: "\(source.name) level", valueText: percent(source.volume),
                        position: Bindable(source).volume, boostFrom: nil, muted: source.muted,
                        level: { source.sentLevel }
                    )
                    .frame(maxWidth: 240)
                    Spacer(minLength: 0)
                    RoutingRemoveButton(label: "Remove \(source.name)") {
                        device.sources.removeAll { $0.id == source.id }
                    }
                }
                .frame(height: 34)
            }
        }
    }
}

/// Where a source goes, in plain words: a pair of channels, or one.
private struct DestinationMenu: View {
    @Bindable var source: SampleSource
    let device: SampleVirtualDevice

    var body: some View {
        Menu {
            if source.channelNames.count == 2 {
                ForEach(Array(stride(from: 0, to: device.channels - 1, by: 2)), id: \.self) { first in
                    Button("Channels \(first + 1)–\(first + 2)") {
                        source.links = [RouteLink(from: 0, to: first), RouteLink(from: 1, to: first + 1)]
                    }
                }
            } else {
                Button("Channels 1 & 2") { source.links = [RouteLink(from: 0, to: 0), RouteLink(from: 0, to: 1)] }
                Divider()
                ForEach(0..<device.channels, id: \.self) { channel in
                    Button("Channel \(channel + 1)") { source.links = [RouteLink(from: 0, to: channel)] }
                }
            }
            Divider()
            Button("Not connected") { source.links = [] }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.tertiary)
                Text(source.destination)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(width: 136, height: 24)
            .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(source.name) goes to")
        .accessibilityValue(source.destination)
    }
}

// MARK: - Cables

private enum CableMetrics {
    static let cardWidth: CGFloat = 268
    static let sourceHeight: CGFloat = 64
    static let gap: CGFloat = 12
    static let deviceHeader: CGFloat = 46
    static let channelRow: CGFloat = 34
    static let port: CGFloat = 16

    static func sourceY(_ index: Int) -> CGFloat { CGFloat(index) * (sourceHeight + gap) }

    static func sourcePortY(_ index: Int, channel: Int, of count: Int) -> CGFloat {
        sourceY(index) + sourceHeight * (CGFloat(channel) + 0.5) / CGFloat(count)
    }

    static func devicePortY(_ channel: Int) -> CGFloat {
        deviceHeader + channelRow * (CGFloat(channel) + 0.5)
    }
}

private struct Cable: Hashable {
    let fromY: CGFloat
    let toY: CGFloat
    let muted: Bool
}

struct RoutingCableEditor: View {
    @Bindable var routing: SampleRouting
    @Bindable var device: SampleVirtualDevice

    var body: some View {
        let sourcesHeight = max(0, CableMetrics.sourceY(device.sources.count) - CableMetrics.gap)
        let deviceHeight = CableMetrics.deviceHeader + CableMetrics.channelRow * CGFloat(device.channels) + 8
        // Worked out here, in the body, so that a change to any link redraws.
        let cables: [Cable] = device.sources.enumerated().flatMap { index, source in
            source.links.sorted { ($0.from, $0.to) < ($1.from, $1.to) }.map { link in
                Cable(
                    fromY: CableMetrics.sourcePortY(index, channel: link.from, of: source.channelNames.count),
                    toY: CableMetrics.devicePortY(link.to), muted: source.muted
                )
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            RoutingCaption(title: "Sources and channels", symbol: "arrow.down.forward.circle") {
                AddSourceMenu(routing: routing, device: device)
            }
            GeometryReader { geometry in
                let rightX = geometry.size.width - CableMetrics.cardWidth
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        for cable in cables {
                            let start = CGPoint(x: CableMetrics.cardWidth + CableMetrics.port / 2, y: cable.fromY)
                            let end = CGPoint(x: rightX - CableMetrics.port / 2, y: cable.toY)
                            let bend = (end.x - start.x) * 0.5
                            var path = Path()
                            path.move(to: start)
                            path.addCurve(
                                to: end,
                                control1: CGPoint(x: start.x + bend, y: start.y),
                                control2: CGPoint(x: end.x - bend, y: end.y)
                            )
                            context.stroke(
                                path,
                                with: .color(cable.muted ? Color.secondary.opacity(0.5) : Color.accentColor.opacity(0.9)),
                                style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: cable.muted ? [5, 5] : [])
                            )
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                    ForEach(Array(device.sources.enumerated()), id: \.element.id) { index, source in
                        CableSourceCard(source: source) {
                            device.sources.removeAll { $0.id == source.id }
                        }
                        .frame(width: CableMetrics.cardWidth, height: CableMetrics.sourceHeight)
                        .offset(y: CableMetrics.sourceY(index))
                    }
                    CableDeviceCard(device: device)
                        .frame(width: CableMetrics.cardWidth, height: deviceHeight)
                        .offset(x: rightX)

                    ForEach(Array(device.sources.enumerated()), id: \.element.id) { index, source in
                        ForEach(source.channelNames.indices, id: \.self) { channel in
                            let port = RoutePort.source(id: source.id, channel: channel)
                            PortButton(
                                connected: source.links.contains { $0.from == channel },
                                armed: routing.armed == port,
                                label: "\(source.name), \(source.channelNames[channel])"
                            ) { routing.click(port, in: device) }
                            .position(
                                x: CableMetrics.cardWidth,
                                y: CableMetrics.sourcePortY(index, channel: channel, of: source.channelNames.count)
                            )
                        }
                    }
                    ForEach(0..<device.channels, id: \.self) { channel in
                        let port = RoutePort.device(channel: channel)
                        PortButton(
                            connected: device.sources.contains { $0.links.contains { $0.to == channel } },
                            armed: routing.armed == port,
                            label: "\(device.name), channel \(channel + 1)"
                        ) { routing.click(port, in: device) }
                        .position(x: rightX, y: CableMetrics.devicePortY(channel))
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
            .frame(height: max(sourcesHeight, deviceHeight))
            .frame(maxWidth: 780)

            Text(routing.armed == nil
                ? "Click a port, then the port on the other side, to connect them. The same two clicks disconnect."
                : "Now click a port on the other side.")
                .font(.system(size: 11))
                .foregroundStyle(routing.armed == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor))
        }
    }
}

private struct CableSourceCard: View {
    @Bindable var source: SampleSource
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            SourceIcon(source: source, size: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(source.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    RoutingMuteButton(muted: $source.muted, name: source.name)
                    ClearSlider(
                        label: "\(source.name) level", valueText: percent(source.volume), position: $source.volume,
                        boostFrom: nil, muted: source.muted, level: { source.sentLevel }
                    )
                }
            }
            // Channel names, each level with its port on the card's edge.
            VStack(spacing: 0) {
                ForEach(source.channelNames, id: \.self) { name in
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
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09)))
        .contextMenu {
            Button("Remove \(source.name)", action: onRemove)
        }
    }
}

private struct CableDeviceCard: View {
    let device: SampleVirtualDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.accentColor, in: .rect(cornerRadius: 6))
                Text(device.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Text("\(device.channels) ch")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: CableMetrics.deviceHeader)
            ForEach(0..<device.channels, id: \.self) { channel in
                HStack(spacing: 8) {
                    Text("\(channel + 1)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, alignment: .trailing)
                    ChannelMeter(level: { device.level(ofChannel: channel) })
                }
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .frame(height: CableMetrics.channelRow)
            }
            Spacer(minLength: 0)
        }
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09)))
    }
}

/// A thin horizontal meter for one of the device's channels.
private struct ChannelMeter: View {
    let level: () -> Double

    var body: some View {
        LevelReader(level: level) { value in
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule()
                        .fill(value > 0.92 ? Color.red : Color.primary.opacity(0.6))
                        .frame(width: geometry.size.width * value)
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
                .fill(connected ? Color.accentColor : Color(nsColor: .windowBackgroundColor))
                .overlay(Circle().strokeBorder(connected || armed ? Color.accentColor : Color.primary.opacity(0.4), lineWidth: 2))
                .overlay(Circle().stroke(Color.accentColor.opacity(armed ? 0.4 : 0), lineWidth: 5).padding(-5))
                .frame(width: CableMetrics.port, height: CableMetrics.port)
                .contentShape(Circle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .help(armed ? "Click the port on the other side" : label)
        .accessibilityLabel(label)
        .accessibilityValue(armed ? "Selected" : (connected ? "Connected" : "Not connected"))
    }
}

// MARK: - Matrix

struct RoutingMatrixEditor: View {
    let routing: SampleRouting
    @Bindable var device: SampleVirtualDevice

    private let cell: CGFloat = 26
    private let gap: CGFloat = 4
    private let headerHeight: CGFloat = 16

    var body: some View {
        let gridWidth = CGFloat(device.channels) * (cell + gap) - gap
        VStack(alignment: .leading, spacing: 10) {
            RoutingCaption(title: "Sources and channels", symbol: "arrow.down.forward.circle") {
                AddSourceMenu(routing: routing, device: device)
            }
            // Three columns with the same row heights. Only the middle one, the
            // squares, scrolls sideways: with 16 channels the names and the
            // level sliders stay where they are.
            HStack(alignment: .top, spacing: 0) {
                names
                ScrollView(.horizontal) {
                    squares.padding(.bottom, 12)
                }
                .frame(maxWidth: gridWidth)
                levels
                Spacer(minLength: 0)
            }
            Text("A filled square sends that source's channel to that channel of the device.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
    }

    /// Left column: each source's icon and name, and its channel names.
    private var names: some View {
        VStack(alignment: .leading, spacing: gap) {
            Text("To channel")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .frame(width: 196, height: headerHeight, alignment: .trailing)
            ForEach(device.sources) { source in
                ForEach(source.channelNames.indices, id: \.self) { channel in
                    HStack(spacing: gap) {
                        HStack(spacing: 8) {
                            if channel == 0 {
                                SourceIcon(source: source)
                                Text(source.name)
                                    .font(.system(size: 13))
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 196, alignment: .leading)
                        Text(source.channelNames[channel])
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                    }
                    .frame(height: cell)
                }
                Divider().frame(height: 1)
            }
            Text("Level")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .frame(width: 196, height: cell, alignment: .trailing)
        }
        .frame(width: 214)
        .padding(.trailing, gap)
    }

    /// Middle column: one square per source channel and device channel.
    private var squares: some View {
        VStack(alignment: .leading, spacing: gap) {
            HStack(spacing: gap) {
                ForEach(0..<device.channels, id: \.self) { channel in
                    Text("\(channel + 1)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: cell)
                }
            }
            .frame(height: headerHeight)
            ForEach(device.sources) { source in
                ForEach(source.channelNames.indices, id: \.self) { channel in
                    HStack(spacing: gap) {
                        ForEach(0..<device.channels, id: \.self) { target in
                            let link = RouteLink(from: channel, to: target)
                            MatrixCell(
                                on: source.links.contains(link), muted: source.muted, size: cell,
                                label: "\(source.name) \(source.channelNames[channel]) to channel \(target + 1)"
                            ) { device.toggle(link, of: source) }
                        }
                    }
                }
                Divider().frame(height: 1)
            }
            HStack(spacing: gap) {
                ForEach(0..<device.channels, id: \.self) { channel in
                    LevelReader(level: { device.level(ofChannel: channel) }) { value in
                        Capsule()
                            .fill(Color.primary.opacity(0.1))
                            .frame(width: 4, height: cell)
                            .overlay(alignment: .bottom) {
                                Capsule()
                                    .fill(value > 0.92 ? Color.red : Color.primary.opacity(0.6))
                                    .frame(height: cell * value)
                            }
                            .frame(width: cell)
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }

    /// Right column: mute, level and remove, on each source's first row.
    private var levels: some View {
        VStack(alignment: .leading, spacing: gap) {
            Color.clear.frame(height: headerHeight)
            ForEach(device.sources) { source in
                ForEach(source.channelNames.indices, id: \.self) { channel in
                    HStack(spacing: 4) {
                        if channel == 0 {
                            RoutingMuteButton(muted: Bindable(source).muted, name: source.name)
                            ClearSlider(
                                label: "\(source.name) level", valueText: percent(source.volume),
                                position: Bindable(source).volume, boostFrom: nil, muted: source.muted,
                                level: { source.sentLevel }
                            )
                            .frame(width: 170)
                            RoutingRemoveButton(label: "Remove \(source.name)") {
                                device.sources.removeAll { $0.id == source.id }
                            }
                        }
                    }
                    .frame(height: cell)
                }
                Divider().frame(height: 1)
            }
        }
        .frame(width: 228, alignment: .leading)
        .padding(.leading, 10)
    }
}

private struct MatrixCell: View {
    let on: Bool
    let muted: Bool
    let size: CGFloat
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(on ? (muted ? Color.secondary : Color.accentColor) : Color.primary.opacity(0.06))
                .overlay {
                    if on {
                        Circle().fill(.white).frame(width: 7, height: 7)
                    }
                }
                .frame(width: size, height: size)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(on ? "Connected" : "Not connected")
    }
}
