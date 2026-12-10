// Throwaway spike: exercises the installed SCSpikeLoopback HAL plug-in.
//  1. plays a tone into the device's output and measures it on its input
//  2. asks the plug-in to add, then remove, a second device at runtime
import CoreAudio
import Foundation

private func translate(_ selector: AudioObjectPropertySelector, _ text: String) -> AudioObjectID {
    var addr = address(selector)
    var qualifier = text as CFString
    var object = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    _ = withUnsafeMutablePointer(to: &qualifier) { pointer in
        AudioObjectGetPropertyData(
            systemObject, &addr, UInt32(MemoryLayout<CFString>.size), pointer, &size, &object
        )
    }
    return object
}

private func setControl(_ plugin: AudioObjectID, _ command: String) -> OSStatus {
    var addr = address(fourCharCode("scdv"))
    var value = command as CFString
    return withUnsafeMutablePointer(to: &value) { pointer in
        AudioObjectSetPropertyData(plugin, &addr, 0, nil, UInt32(MemoryLayout<CFString>.size), pointer)
    }
}

private func fourCharCode(_ text: String) -> UInt32 {
    text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
}

func runDriverScenario(seconds: Double) throws -> [String: Any] {
    let device = translate(kAudioHardwarePropertyTranslateUIDToDevice, "sc-spike-loopback-1")
    guard device != kAudioObjectUnknown else {
        return ["loaded": false, "error": "device sc-spike-loopback-1 not found — is the driver installed and coreaudiod restarted?"]
    }
    let sampleRate = try getScalar(device, kAudioDevicePropertyNominalSampleRate, Float64(0))
    var result: [String: Any] = ["loaded": true, "sampleRate": sampleRate]

    // --- 1. Loopback: tone out, measure in. ---
    final class State {
        var phase = 0.0
        var callbacks = 0
        var goertzel: Goertzel
        var peak: Float = 0
        var firstNonZeroFrame = -1
        var framesSeen = 0
        init(sampleRate: Double) { goertzel = Goertzel(frequency: 440, sampleRate: sampleRate) }
    }
    let state = State(sampleRate: sampleRate)
    let increment = 2.0 * Double.pi * 440.0 / sampleRate
    var procID: AudioDeviceIOProcID?
    try check(
        AudioDeviceCreateIOProcIDWithBlock(&procID, device, DispatchQueue(label: "sc.spike.driver.io")) {
            _, inputData, _, outputData, _ in
            state.callbacks += 1
            let output = UnsafeMutableAudioBufferListPointer(outputData)
            for buffer in output {
                guard let data = buffer.mData, buffer.mNumberChannels > 0 else { continue }
                let channels = Int(buffer.mNumberChannels)
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                let out = data.assumingMemoryBound(to: Float.self)
                for frame in 0..<frames {
                    let value = Float(sin(state.phase)) * 0.25
                    state.phase += increment
                    for channel in 0..<channels { out[frame * channels + channel] = value }
                }
            }
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            if let first = input.first, let data = first.mData, first.mNumberChannels > 0 {
                let channels = Int(first.mNumberChannels)
                let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                let samples = data.assumingMemoryBound(to: Float.self)
                for frame in 0..<frames {
                    let x = samples[frame * channels]
                    if x != 0, state.firstNonZeroFrame < 0 { state.firstNonZeroFrame = state.framesSeen + frame }
                    state.peak = max(state.peak, abs(x))
                    state.goertzel.push(x)
                }
                state.framesSeen += frames
            }
        },
        "create IOProc on loopback device"
    )
    try check(AudioDeviceStart(device, procID), "start loopback device")
    Thread.sleep(forTimeInterval: seconds)
    AudioDeviceStop(device, procID)
    if let procID { AudioDeviceDestroyIOProcID(device, procID) }
    result["loopback"] = [
        "callbacks": state.callbacks,
        "tone440AmplitudeOnInput": state.goertzel.amplitude,
        "expectedAmplitude": 0.25,
        "peakOnInput": Double(state.peak),
        "roundTripLatencyFrames": state.firstNonZeroFrame,
    ]

    // --- 2. Dynamic device add / remove through the custom property. ---
    let plugin = translate(kAudioHardwarePropertyTranslateBundleIDToPlugIn, "dev.soundcontrol.spike.driver")
    guard plugin != kAudioObjectUnknown else {
        result["dynamic"] = ["error": "plug-in object not found by bundle ID"]
        return result
    }
    func dynamicExists() -> Bool {
        translate(kAudioHardwarePropertyTranslateUIDToDevice, "sc-spike-loopback-dynamic") != kAudioObjectUnknown
    }
    let before = dynamicExists()
    let addStatus = setControl(plugin, "add:SC Spike Dynamic")
    Thread.sleep(forTimeInterval: 1.5)
    let afterAdd = dynamicExists()
    let removeStatus = setControl(plugin, "remove")
    Thread.sleep(forTimeInterval: 1.5)
    let afterRemove = dynamicExists()
    result["dynamic"] = [
        "existsBefore": before, "addStatus": Int(addStatus), "existsAfterAdd": afterAdd,
        "removeStatus": Int(removeStatus), "existsAfterRemove": afterRemove,
    ]
    return result
}
