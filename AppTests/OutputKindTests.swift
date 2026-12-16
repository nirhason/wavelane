import AppKit
import AudioEngine
@testable import MenuBarApp
import Testing

@Suite struct OutputKindTests {
    @Test(arguments: [
        ("DELL U4025QW", Transport.displayPort, OutputKind.display),
        ("Studio Display Speakers", .usb, .display),
        ("LG TV", .hdmi, .display),
        ("Mac mini Speakers", .builtIn, .speakers),
        ("External Headphones", .builtIn, .headphones),
        ("WH-1000XM5", .bluetooth, .headphones),
        ("Kitchen Speaker", .bluetooth, .speakers),
        ("My AirPods", .bluetooth, .airPods),
        ("My AirPods Pro", .bluetooth, .airPodsPro),
        ("My AirPods Max", .bluetooth, .airPodsMax),
        ("Beats Studio Pro", .bluetooth, .beats),
        ("HomePod mini", .airPlay, .homePod),
        ("Living Room", .airPlay, .airPlay),
        ("PD400X Podcast Microphone", .usb, .headphones),
        ("USB Audio", .usb, .speakers),
        ("Loop", .virtual, .virtual),
        ("", .other, .speakers),
    ])
    func anOutputIsToldByItsNameAndConnection(name: String, transport: Transport, kind: OutputKind) {
        #expect(OutputKind(name: name, transport: transport) == kind)
    }

    @Test func everySymbolExists() {
        let kinds: [OutputKind] = [
            .speakers, .display, .headphones, .airPods, .airPodsPro, .airPodsMax, .beats, .homePod, .airPlay, .virtual,
        ]
        for kind in kinds {
            #expect(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil) != nil, "\(kind.symbol)")
        }
        #expect(NSImage(named: NSImage.bluetoothTemplateName) != nil)
    }
}
