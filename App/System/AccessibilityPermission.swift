import ApplicationServices

/// Intercepting the keyboard's volume keys needs the Accessibility permission.
enum AccessibilityPermission {
    static var isGranted: Bool { AXIsProcessTrusted() }

    /// Shows the system dialog that leads to System Settings. The system shows
    /// it at most once per launch.
    static func prompt() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
}
