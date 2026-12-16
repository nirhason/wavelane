import CoreAudio
import Foundation

public struct HALError: Error, Equatable, Sendable, CustomStringConvertible {
    public let operation: String
    public let status: Int32

    public init(operation: String, status: Int32) {
        self.operation = operation
        self.status = status
    }

    public var description: String { "\(operation) failed (\(status))" }
}

/// Typed access to Core Audio object properties.
enum AudioObject {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(object, &address)
    }

    static func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(object, &address),
              AudioObjectIsPropertySettable(object, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    static func get<T: BitwiseCopyable>(
        _ object: AudioObjectID, _ address: AudioObjectPropertyAddress, default initial: T
    ) throws -> T {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        guard status == noErr else { throw HALError(operation: "get \(address.mSelector)", status: status) }
        return value
    }

    static func getArray<T: BitwiseCopyable>(
        _ object: AudioObjectID, _ address: AudioObjectPropertyAddress, of _: T.Type
    ) throws -> [T] {
        var address = address
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size)
        guard status == noErr else { throw HALError(operation: "size \(address.mSelector)", status: status) }
        let capacity = Int(size) / MemoryLayout<T>.stride
        guard capacity > 0 else { return [] }
        let buffer = UnsafeMutablePointer<T>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer)
        guard status == noErr else { throw HALError(operation: "get \(address.mSelector)", status: status) }
        // Never read past what was allocated, whatever size the driver reports back.
        return Array(UnsafeBufferPointer(start: buffer, count: min(Int(size) / MemoryLayout<T>.stride, capacity)))
    }

    static func getString(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) throws -> String {
        var address = address
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        guard status == noErr else { throw HALError(operation: "get \(address.mSelector)", status: status) }
        return (value?.takeRetainedValue() as String?) ?? ""
    }

    static func setString(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ text: String) throws {
        var address = address
        var value = text as CFString
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<CFString>.size), $0)
        }
        guard status == noErr else { throw HALError(operation: "set \(address.mSelector)", status: status) }
    }

    static func set<T: BitwiseCopyable>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) throws {
        var address = address
        var value = value
        let status = AudioObjectSetPropertyData(
            object, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value
        )
        guard status == noErr else { throw HALError(operation: "set \(address.mSelector)", status: status) }
    }

    /// Total channels across the device's streams in one direction.
    static func channelCount(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let capacity = Int(size)
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: capacity, alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        return channelCount(bufferListBytes: UnsafeRawBufferPointer(start: raw, count: min(Int(size), capacity)))
    }

    /// Sums `mNumberChannels` over an `AudioBufferList` held in `bytes`. A list
    /// that claims more buffers than the bytes hold counts as zero channels:
    /// the contents come from a device driver and are not trusted.
    static func channelCount(bufferListBytes bytes: UnsafeRawBufferPointer) -> Int {
        guard let header = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers),
              bytes.count >= header else { return 0 }
        let buffers = Int(bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
        let stride = MemoryLayout<AudioBuffer>.stride
        guard buffers <= (bytes.count - header) / stride else { return 0 }
        return (0..<buffers).reduce(0) { total, index in
            total + Int(bytes.loadUnaligned(fromByteOffset: header + index * stride, as: UInt32.self))
        }
    }

    static func device(forUID uid: DeviceUID) -> AudioObjectID? {
        translate(kAudioHardwarePropertyTranslateUIDToDevice, uid)
    }

    /// The object the system knows by this text.
    static func translate(_ selector: AudioObjectPropertySelector, _ text: String) -> AudioObjectID? {
        var address = Self.address(selector)
        var qualifier = text as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &qualifier) { pointer in
            AudioObjectGetPropertyData(
                system, &address, UInt32(MemoryLayout<CFString>.size), pointer, &size, &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static func processObject(forPID pid: pid_t) -> AudioObjectID? {
        var address = Self.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            system, &address, UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
}

/// Names of the private Core Audio objects this app creates, so that they can
/// be recognised and left out of device lists.
enum SessionNaming {
    static let prefix = "sc."
}
