// Throwaway spike code: minimal Core Audio HAL helpers.
import CoreAudio
import Foundation

struct HALError: Error, CustomStringConvertible {
    let operation: String
    let status: OSStatus
    var description: String { "\(operation) failed: \(status) ('\(fourCC(UInt32(bitPattern: status)))')" }
}

func fourCC(_ value: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xff) }
    guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return String(value) }
    return String(bytes: bytes, encoding: .ascii) ?? String(value)
}

func check(_ status: OSStatus, _ operation: String) throws {
    if status != noErr { throw HALError(operation: operation, status: status) }
}

let systemObject = AudioObjectID(kAudioObjectSystemObject)

func address(
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func getScalar<T>(
    _ object: AudioObjectID,
    _ selector: AudioObjectPropertySelector,
    _ initial: T,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
) throws -> T {
    var addr = address(selector, scope)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value), "get '\(fourCC(selector))'")
    return value
}

func getArray<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, of _: T.Type) throws -> [T] {
    var addr = address(selector)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size), "size '\(fourCC(selector))'")
    let count = Int(size) / MemoryLayout<T>.stride
    guard count > 0 else { return [] }
    let buffer = UnsafeMutablePointer<T>.allocate(capacity: count)
    defer { buffer.deallocate() }
    try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, buffer), "get '\(fourCC(selector))'")
    return Array(UnsafeBufferPointer(start: buffer, count: Int(size) / MemoryLayout<T>.stride))
}

func getString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
    var addr = address(selector)
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var value: Unmanaged<CFString>?
    try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value), "get '\(fourCC(selector))'")
    return (value?.takeRetainedValue() as String?) ?? ""
}

func processObject(forPID pid: pid_t) throws -> AudioObjectID {
    var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
    var qualifier = pid
    var object = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    try check(
        AudioObjectGetPropertyData(
            systemObject, &addr, UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &object
        ),
        "translate PID \(pid)"
    )
    guard object != kAudioObjectUnknown else {
        throw HALError(operation: "PID \(pid) has no audio process object", status: -1)
    }
    return object
}

func defaultOutputDeviceUID() throws -> String {
    let device = try getScalar(systemObject, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
    return try getString(device, kAudioDevicePropertyDeviceUID)
}

/// Every process Core Audio knows about, with the fields the mixer needs.
func audioProcesses() throws -> [[String: Any]] {
    try getArray(systemObject, kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self).map { object in
        let pid = (try? getScalar(object, kAudioProcessPropertyPID, pid_t(0))) ?? -1
        let bundleID = (try? getString(object, kAudioProcessPropertyBundleID)) ?? ""
        let output = (try? getScalar(object, kAudioProcessPropertyIsRunningOutput, UInt32(0))) ?? 0
        let input = (try? getScalar(object, kAudioProcessPropertyIsRunningInput, UInt32(0))) ?? 0
        return [
            "object": Int(object), "pid": Int(pid), "bundleID": bundleID,
            "runningOutput": output != 0, "runningInput": input != 0,
        ]
    }
}
