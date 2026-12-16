import AudioEngine
import SwiftUI

/// Each source is a row, as in the panel. No channels to think about unless
/// a row's destination is changed.
struct RoutingListEditor: View {
    let routing: RoutingModel
    let device: VirtualDevice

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
                let input = routing.mixer.device(source.reference)
                HStack(spacing: 10) {
                    SourceIcon(source: source, transport: input?.transport)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(source.name)
                            .font(.system(size: 13))
                            .lineLimit(1)
                        Text(source.kind == .app ? "App" : input == nil ? "Input · not connected" : "Input")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 168, alignment: .leading)
                    DestinationMenu(source: source, channels: device.channels) { links in
                        routing.changeSource(source.id, of: device.id) { $0.links = links }
                    }
                    SourceMute(routing: routing, device: device, source: source)
                    SourceSlider(routing: routing, device: device, source: source)
                        .frame(maxWidth: 240)
                    Spacer(minLength: 0)
                    RoutingRemoveButton(label: "Remove \(source.name)") {
                        routing.removeSource(source.id, of: device.id)
                    }
                }
                .frame(height: 34)
            }
        }
    }
}

/// Where a source goes, in plain words: a pair of channels, or one.
private struct DestinationMenu: View {
    let source: RoutingSource
    let channels: Int
    let onChoose: (Set<RouteLink>) -> Void

    private var current: String { RoutingWords.destination(source.links, sourceChannels: source.channels) }

    var body: some View {
        Menu {
            ForEach(RoutingWords.destinations(sourceChannels: source.channels, deviceChannels: channels), id: \.self) { links in
                Button(RoutingWords.destination(links, sourceChannels: source.channels)) { onChoose(links) }
            }
            Divider()
            Button("Not connected") { onChoose([]) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.tertiary)
                Text(current)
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
        .accessibilityValue(current)
    }
}
