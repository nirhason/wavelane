import AudioEngine
import SwiftUI

private enum MatrixMetrics {
    static let cell: CGFloat = 26
    static let gap: CGFloat = 4
    static let headerHeight: CGFloat = 16
}

/// A grid of source channels against device channels. Exact, and it stays
/// tidy with many channels.
struct RoutingMatrixEditor: View {
    let routing: RoutingModel
    let device: VirtualDevice

    var body: some View {
        let gridWidth = CGFloat(device.channels) * (MatrixMetrics.cell + MatrixMetrics.gap) - MatrixMetrics.gap
        VStack(alignment: .leading, spacing: 10) {
            RoutingCaption(title: "Sources and channels", symbol: "arrow.down.forward.circle") {
                AddSourceMenu(routing: routing, device: device)
            }
            // Three columns with the same row heights. Only the middle one, the
            // squares, scrolls sideways: with many channels the names and the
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
        VStack(alignment: .leading, spacing: MatrixMetrics.gap) {
            Text("To channel")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .frame(width: 196, height: MatrixMetrics.headerHeight, alignment: .trailing)
            ForEach(device.sources) { source in
                let names = RoutingWords.channelNames(source.channels)
                ForEach(names.indices, id: \.self) { channel in
                    HStack(spacing: MatrixMetrics.gap) {
                        HStack(spacing: 8) {
                            if channel == 0 {
                                SourceIcon(source: source, transport: routing.mixer.device(source.reference)?.transport)
                                Text(source.name)
                                    .font(.system(size: 13))
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 196, alignment: .leading)
                        Text(names[channel])
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                    }
                    .frame(height: MatrixMetrics.cell)
                }
                Divider().frame(height: 1)
            }
            Text("Level")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .frame(width: 196, height: MatrixMetrics.cell, alignment: .trailing)
        }
        .frame(width: 214)
        .padding(.trailing, MatrixMetrics.gap)
    }

    /// Middle column: one square per source channel and device channel.
    private var squares: some View {
        VStack(alignment: .leading, spacing: MatrixMetrics.gap) {
            HStack(spacing: MatrixMetrics.gap) {
                ForEach(0..<device.channels, id: \.self) { channel in
                    Text("\(channel + 1)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: MatrixMetrics.cell)
                }
            }
            .frame(height: MatrixMetrics.headerHeight)
            ForEach(device.sources) { source in
                ForEach(0..<source.channels, id: \.self) { channel in
                    MatrixRow(
                        targets: Set(source.links.filter { $0.from == channel }.map(\.to)), channels: device.channels,
                        muted: source.muted, name: "\(source.name) \(RoutingWords.channelNames(source.channels)[channel])"
                    ) { routing.toggle(RouteLink(from: channel, to: $0), ofSource: source.id, in: device.id) }
                    .equatable()
                }
                Divider().frame(height: 1)
            }
            HStack(spacing: MatrixMetrics.gap) {
                ForEach(0..<device.channels, id: \.self) { channel in
                    MeterReader(meter: { routing.level(ofChannel: channel, of: device) }) { reading in
                        Capsule()
                            .fill(Color.primary.opacity(0.1))
                            .frame(width: 4, height: MatrixMetrics.cell)
                            .overlay(alignment: .bottom) {
                                Capsule()
                                    .fill(reading.limited ? Clear.clipping : Color.primary.opacity(0.6))
                                    .frame(height: MatrixMetrics.cell * reading.position)
                            }
                            .frame(width: MatrixMetrics.cell)
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }

    /// Right column: mute, level and remove, on each source's first row.
    private var levels: some View {
        VStack(alignment: .leading, spacing: MatrixMetrics.gap) {
            Color.clear.frame(height: MatrixMetrics.headerHeight)
            ForEach(device.sources) { source in
                ForEach(0..<source.channels, id: \.self) { channel in
                    HStack(spacing: 4) {
                        if channel == 0 {
                            SourceMute(routing: routing, device: device, source: source)
                            SourceSlider(routing: routing, device: device, source: source)
                                .frame(width: 170)
                            RoutingRemoveButton(label: "Remove \(source.name)") {
                                routing.removeSource(source.id, of: device.id)
                            }
                        }
                    }
                    .frame(height: MatrixMetrics.cell)
                }
                Divider().frame(height: 1)
            }
        }
        .frame(width: 228, alignment: .leading)
        .padding(.leading, 10)
    }
}

/// The squares of one source channel. Drawn again only when one of them
/// changes: a slider that moves redraws the window many times a second, and
/// there may be hundreds of squares.
private struct MatrixRow: View, @MainActor Equatable {
    let targets: Set<Int>
    let channels: Int
    let muted: Bool
    let name: String
    let onToggle: (Int) -> Void

    static func == (a: MatrixRow, b: MatrixRow) -> Bool {
        a.targets == b.targets && a.channels == b.channels && a.muted == b.muted && a.name == b.name
    }

    var body: some View {
        HStack(spacing: MatrixMetrics.gap) {
            ForEach(0..<channels, id: \.self) { target in
                let on = targets.contains(target)
                let label = "\(name) to channel \(target + 1)"
                Button { onToggle(target) } label: {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(on ? (muted ? Color.secondary : Clear.accent) : Color.primary.opacity(0.06))
                        .overlay {
                            if on { Circle().fill(.white).frame(width: 7, height: 7) }
                        }
                        .frame(width: MatrixMetrics.cell, height: MatrixMetrics.cell)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(label)
                .accessibilityLabel(label)
                .accessibilityValue(on ? "Connected" : "Not connected")
            }
        }
    }
}
