// ToneGen — plays a quiet sine tone to the default output so that tap
// behaviour can be measured against a known signal.
// Usage: ToneGen <frequencyHz> <seconds> [amplitude] [deviceUID]
// With a device UID the tone goes to that output instead of the default one,
// so that a check can run on an output nobody is listening to.
//
// A tone sent to a named output ends the moment it would play anywhere
// else. AVAudioEngine follows the default output when that changes, also
// after it was given a device of its own: on 2026-12-16 a tone meant for
// an unused USB output moved to the monitor that way and stayed there.
import AVFoundation
import CoreAudio
import Foundation

let args = CommandLine.arguments
let frequency = args.count > 1 ? Double(args[1]) ?? 440 : 440
let seconds = args.count > 2 ? Double(args[2]) ?? 5 : 5
let amplitude = args.count > 3 ? Float(args[3]) ?? 0.02 : 0.02

let engine = AVAudioEngine()
var chosenDevice: AudioObjectID?

/// The device the engine's output plays to right now.
func currentDevice() -> AudioObjectID? {
    guard let unit = engine.outputNode.audioUnit else { return nil }
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioUnitGetProperty(
        unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size
    )
    return status == noErr ? device : nil
}

func leave(_ why: String) -> Never {
    engine.stop()
    FileHandle.standardError.write("ToneGen: stopped, \(why)\n".data(using: .utf8)!)
    exit(2)
}

if args.count > 4 {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
    )
    var uid = args[4] as CFString
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let found = withUnsafePointer(to: &uid) {
        AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<CFString>.size), $0, &size, &device
        )
    }
    guard found == noErr, device != kAudioObjectUnknown, let unit = engine.outputNode.audioUnit,
          AudioUnitSetProperty(
              unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
              &device, UInt32(MemoryLayout<AudioObjectID>.size)
          ) == noErr
    else {
        FileHandle.standardError.write("ToneGen: no output device \(args[4])\n".data(using: .utf8)!)
        exit(1)
    }
    chosenDevice = device
}
let sampleRate = engine.outputNode.inputFormat(forBus: 0).sampleRate
let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
let increment = 2.0 * Double.pi * frequency / sampleRate
var phase = 0.0

let source = AVAudioSourceNode { _, _, frameCount, audioBufferList in
    let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
    for frame in 0..<Int(frameCount) {
        let value = Float(sin(phase)) * amplitude
        phase += increment
        if phase > 2.0 * Double.pi { phase -= 2.0 * Double.pi }
        for buffer in buffers {
            buffer.mData!.assumingMemoryBound(to: Float.self)[frame] = value
        }
    }
    return noErr
}

engine.attach(source)
engine.connect(source, to: engine.mainMixerNode, format: format)
do {
    try engine.start()
} catch {
    FileHandle.standardError.write("ToneGen: \(error)\n".data(using: .utf8)!)
    exit(1)
}
print(getpid())
fflush(stdout)
if let chosenDevice {
    // The engine says so when its output changes under it...
    _ = NotificationCenter.default.addObserver(
        forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { _ in leave("the output changed") }
    // ...and the device is looked at as well, in case it does not.
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        Thread.sleep(forTimeInterval: 0.1)
        if currentDevice() != chosenDevice { leave("it was no longer on its output") }
    }
} else {
    Thread.sleep(forTimeInterval: seconds)
}
engine.stop()
