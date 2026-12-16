// What the installed audio driver says of itself. Reads only.
//   swift Scripts/driver-status.swift
import CoreAudio
import Foundation

func code(_ text: String) -> AudioObjectPropertySelector { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
        mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
    )
}

var plugIn = AudioObjectID(kAudioObjectUnknown)
var size = UInt32(MemoryLayout<AudioObjectID>.size)
var translate = address(kAudioHardwarePropertyTranslateBundleIDToPlugIn)
var bundleID = "dev.wavelane.driver" as CFString
_ = withUnsafeMutablePointer(to: &bundleID) {
    AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &translate, UInt32(MemoryLayout<CFString>.size), $0, &size, &plugIn
    )
}
let installed = FileManager.default.fileExists(atPath: "/Library/Audio/Plug-Ins/HAL/WavelaneAudio.driver")
guard plugIn != kAudioObjectUnknown else {
    print(installed ? "Installed, but the audio service has not loaded it." : "Not installed.")
    exit(1)
}

func text(_ selector: String) -> String {
    var property = address(code(selector))
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<CFString?>.size)
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(plugIn, &property, 0, nil, &size, $0) }
    return status == noErr ? (value?.takeRetainedValue() as String? ?? "") : "error \(status)"
}

print("Protocol \(text("wlvr"))\n\nDevices it keeps:\n\(text("wlls"))\n\nClients:\n\(text("wlst"))")
