import AppKit
import AudioEngine

/// What is said before an update is installed. Wavelane has to quit for it,
/// and an output whose volume it makes itself is then at full volume at once.
struct InstallNotice: Equatable {
    var title: String
    var text: String

    init(version: String, snapshot: EngineSnapshot) {
        title = "Install Wavelane \(version) now?"
        let quits = "Wavelane quits to install it, and opens again when it is done."
        if let output = Self.outputThatJumps(in: snapshot) {
            text = "\(quits) Until then, \(output) plays at full volume. Pause what is playing first."
        } else {
            text = "\(quits) Until then, the volume and output you chose for each app are not in effect."
        }
    }

    /// The output in use, if only Wavelane keeps it below full volume.
    private static func outputThatJumps(in snapshot: EngineSnapshot) -> String? {
        let output = snapshot.output
        guard output.control == .software, output.muted || output.level < 1 else { return nil }
        // Given up on, or never started: it is at full volume already.
        if snapshot.safeMode { return nil }
        if case .quarantined = snapshot.softwareVolumeStatus { return nil }
        return snapshot.devices.first { $0.uid == output.deviceUID }?.name ?? "the output"
    }

    /// True if the user chose to install. The question comes up when the
    /// download is done, and by then they may be typing somewhere else: it
    /// is shown in front, but takes no keyboard, and Return does not answer
    /// yes to something that can make the sound jump.
    @MainActor
    func ask() -> Bool {
        let alert = alert()
        DispatchQueue.main.async { alert.window.orderFrontRegardless() }
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor
    func alert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Install and Reopen").keyEquivalent = ""
        alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
        return alert
    }
}
