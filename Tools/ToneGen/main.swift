// ToneGen — plays a quiet sine tone to the default output so that tap
// behaviour can be measured against a known signal.
// Usage: ToneGen <frequencyHz> <seconds> [amplitude] [deviceUID]
// With a device UID the tone goes to that output instead of the default one,
// so that a check can run on an output nobody is listening to.
import AVFoundation
import CoreAudio
import Foundation

let args = CommandLine.arguments
let frequency = args.count > 1 ? Double(args[1]) ?? 440 : 440
let seconds = args.count > 2 ? Double(args[2]) ?? 5 : 5
let amplitude = args.count > 3 ? Float(args[3]) ?? 0.02 : 0.02

let engine = AVAudioEngine()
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
Thread.sleep(forTimeInterval: seconds)
engine.stop()
