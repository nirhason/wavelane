import AudioEngine

/// What the panel says under the Output row when the output's sound is
/// ours to change and we cannot change it.
enum OutputNotice: Equatable {
    case needsAccessForVolume
    case needsAccessForTone
    case volumeStopped
    case toneStopped

    static func choose(for snapshot: EngineSnapshot) -> OutputNotice? {
        let volumeIsOurs = snapshot.output.control == .software
        // On an output with a volume of its own, our only session there is
        // the one that carries its equaliser and balance.
        let toneIsHeard = snapshot.outputToneAvailable && !snapshot.outputTone.isFlat
        guard volumeIsOurs || toneIsHeard else { return nil }
        if snapshot.capturePermission == .denied {
            return volumeIsOurs ? .needsAccessForVolume : .needsAccessForTone
        }
        if case .quarantined = snapshot.softwareVolumeStatus {
            return volumeIsOurs ? .volumeStopped : .toneStopped
        }
        return nil
    }

    var text: String {
        switch self {
        case .needsAccessForVolume: "Wavelane needs audio access to change the volume"
        case .needsAccessForTone: "Wavelane needs audio access to change the sound"
        case .volumeStopped: "Software volume stopped responding"
        case .toneStopped: "The equalizer stopped responding"
        }
    }
}
