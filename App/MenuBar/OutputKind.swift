import AppKit
import AudioEngine
import SwiftUI

/// What one listens through on an output, for its symbol. macOS tells how a
/// device is connected, not what it is, so the name helps: a Bluetooth
/// device is taken for headphones unless its name says otherwise.
enum OutputKind: Equatable {
    case speakers, display, headphones, airPods, airPodsPro, airPodsMax, beats, homePod, airPlay, virtual

    init(name: String, transport: Transport) {
        let name = name.lowercased()
        func says(_ words: String...) -> Bool { words.contains { name.contains($0) } }

        if says("airpods") {
            self = says("max") ? .airPodsMax : says("pro") ? .airPodsPro : .airPods
        } else if says("homepod") {
            self = .homePod
        } else if says("beats") {
            self = .beats
        } else if says("headphone", "headset", "earphone", "earbud", "buds") {
            self = .headphones
        } else if says("display", "monitor") {
            // Apple's own displays are connected as USB devices.
            self = .display
        } else if says("speaker", "soundbar", "soundlink", "boom") {
            self = .speakers
        } else {
            switch transport {
            case .displayPort, .hdmi: self = .display
            case .bluetooth: self = .headphones
            case .airPlay: self = .airPlay
            case .virtual, .aggregate: self = .virtual
            // The output of a USB microphone is its headphone socket.
            case .usb where says("microphone", " mic"): self = .headphones
            default: self = .speakers
            }
        }
    }

    var symbol: String {
        switch self {
        case .speakers: "hifispeaker.fill"
        case .display: "display"
        case .headphones: "headphones"
        case .airPods: "airpods"
        case .airPodsPro: "airpodspro"
        case .airPodsMax: "airpodsmax"
        case .beats: "beats.headphones"
        case .homePod: "homepod.fill"
        case .airPlay: "airplayaudio"
        case .virtual: "waveform"
        }
    }
}

extension DeviceInfo {
    var outputKind: OutputKind { OutputKind(name: name, transport: transport) }
}

/// An output's symbol, with the Bluetooth mark in its corner when that is
/// how it is connected.
struct OutputSymbol: View {
    let kind: OutputKind
    let isBluetooth: Bool

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: 12, weight: .medium))
            .frame(width: 24, height: 22)
            .overlay(alignment: .bottomTrailing) {
                if isBluetooth {
                    Image(nsImage: NSImage(named: NSImage.bluetoothTemplateName) ?? NSImage())
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 8, height: 9)
                        // Beside the symbol, a little into the panel's
                        // margin, so that it covers nothing.
                        .offset(x: 5, y: -1)
                }
            }
    }
}
