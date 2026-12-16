import AudioEngine
import AppKit
import CoreGraphics

/// Listens for the volume keys ahead of the system and, when we are the
/// volume control, handles them instead of it.
@MainActor
final class MediaKeyTap {
    /// What the key means with these held down, or nil when it was taken
    /// for something else altogether (a shortcut being recorded).
    private let action: (VolumeKey, KeyShortcut.Modifiers) -> MediaKeyAction?
    private let shouldIntercept: (MediaKeyAction) -> Bool
    private let handle: (MediaKeyAction) -> Void
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    init(
        action: @escaping (VolumeKey, KeyShortcut.Modifiers) -> MediaKeyAction?,
        shouldIntercept: @escaping (MediaKeyAction) -> Bool, handle: @escaping (MediaKeyAction) -> Void
    ) {
        self.action = action
        self.shouldIntercept = shouldIntercept
        self.handle = handle
    }

    private static let log = LogChannel(category: "keys")

    /// The tap exists and the system has it enabled.
    var isActive: Bool {
        guard let port else { return false }
        return CGEvent.tapIsEnabled(tap: port)
    }

    /// False without the Accessibility permission.
    @discardableResult
    func start() -> Bool {
        if port != nil {
            if isActive { return true }
            // Switched off by the system, and switching it on again failed.
            stop()
        }
        guard AccessibilityPermission.isGranted else { return false }
        let mask = CGEventMask(1) << CGEventMask(MediaKeyDecoder.systemDefinedEventType)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: mediaKeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
        Self.log.notice("listening for the volume keys")
        return true
    }

    func stop() {
        if port != nil { Self.log.notice("volume keys released to the system") }
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        port = nil
        source = nil
    }

    /// Follows the permission: starts the tap once access is granted and
    /// removes it the moment access is taken away.
    func syncWithPermission() {
        if AccessibilityPermission.isGranted {
            start()
        } else if port != nil {
            stop()
        }
    }

    /// True means: swallow the event and handle it ourselves.
    func verdict(for action: MediaKeyAction?, tapActive: Bool? = nil) -> Bool {
        guard let action else { return false }
        return (tapActive ?? isActive) && shouldIntercept(action)
    }

    /// True means the event was handled here and must not reach the system.
    fileprivate func swallows(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // The system switches a tap off if it ever responds slowly.
            guard AccessibilityPermission.isGranted else {
                // Not from inside the tap's own callback.
                DispatchQueue.main.async { [weak self] in self?.syncWithPermission() }
                return false
            }
            Self.log.error("the system switched the volume-key tap off; switching it back on")
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        guard type.rawValue == MediaKeyDecoder.systemDefinedEventType,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == MediaKeyDecoder.mediaKeySubtype else { return false }
        guard let key = MediaKeyDecoder.decode(data1: nsEvent.data1) else { return false }
        guard let action = action(key, KeyShortcut.Modifiers(event.flags)) else { return true }
        guard verdict(for: action) else { return false }
        handle(action)
        return true
    }
}

/// C entry point. The tap's run-loop source is on the main run loop, so this
/// always runs on the main thread.
private func mediaKeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    // Already on the main thread; nothing is handed to another one.
    nonisolated(unsafe) let tapPointer = userInfo
    nonisolated(unsafe) let tapEvent = event
    let swallowed = MainActor.assumeIsolated {
        Unmanaged<MediaKeyTap>.fromOpaque(tapPointer).takeUnretainedValue().swallows(type: type, event: tapEvent)
    }
    return swallowed ? nil : Unmanaged.passUnretained(event)
}
