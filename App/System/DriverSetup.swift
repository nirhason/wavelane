import AppKit
import AudioEngine
import Security

/// Puts the audio driver that comes inside the app on the Mac, or takes it
/// off again. macOS asks for an administrator's password in its own window;
/// the app never sees it.
enum DriverSetup {
    case install, remove

    /// The driver as it lies inside the app.
    static var driverInApp: URL? {
        guard let url = Bundle.main.resourceURL?.appending(path: DriverInstall.bundleName),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// What macOS's password window says the password is for.
    var prompt: String {
        switch self {
        case .install: "Wavelane wants to install its audio driver, which virtual devices need. Sound pauses for about a second."
        case .remove: "Wavelane wants to remove its audio driver. Sound pauses for about a second."
        }
    }

    private var failure: String {
        switch self {
        case .install: "The audio driver could not be installed."
        case .remove: "The audio driver could not be removed."
        }
    }

    /// What a driver's signature must say to be installed: the driver of
    /// this product, signed by whoever signed the program that is running.
    /// Read from the running program, which macOS vouches for, and not from
    /// a file in the app's folder, which could have been changed since.
    static var requirement: String? {
        var running: SecCode?
        var onDisk: SecStaticCode?
        var facts: CFDictionary?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCheckValidity(running, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(running, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &facts) == errSecSuccess,
              let signature = facts as? [String: Any],
              let team = signature[kSecCodeInfoTeamIdentifier as String] as? String,
              let identifier = signature[kSecCodeInfoIdentifier as String] as? String, identifier.hasSuffix(".app")
        else { return nil }
        return DriverInstall.requirement(identifier: identifier.dropLast(4) + ".driver", team: team)
    }

    /// The commands, as an administrator; nil when the app has no driver in
    /// it or is not signed by a developer.
    var script: String? {
        guard let requirement = Self.requirement else { return nil }
        let commands: String
        switch self {
        case .install:
            guard let driver = Self.driverInApp else { return nil }
            commands = DriverInstall(signedBy: requirement).installScript(from: driver.path)
        case .remove:
            commands = DriverInstall(signedBy: requirement).removeScript
        }
        return DriverInstall.appleScript(running: commands, asAdministrator: true, prompt: prompt)
    }

    /// Waits while macOS asks for the password and the commands run. The
    /// engine sees the audio service start again and takes it from there.
    @MainActor func run() {
        guard let script, let appleScript = NSAppleScript(source: script) else {
            return Self.tell(failure, "This copy of Wavelane is incomplete or was changed after it was made. Download Wavelane again.")
        }
        var error: NSDictionary?
        appleScript.executeAndReturnError(&error)
        guard let error else { return }
        // The user pressed Cancel in the password window.
        if error[NSAppleScript.errorNumber] as? Int == -128 { return }
        Self.tell(failure, error[NSAppleScript.errorMessage] as? String ?? "macOS gave no reason.")
    }

    @MainActor private static func tell(_ message: String, _ reason: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = reason
        NSApp.activate()
        alert.runModal()
    }
}
