import Foundation

/// The commands that put the audio driver on a Mac and take it off again.
/// The app runs them as an administrator, after macOS has asked for a
/// password; nothing else of Wavelane is ever installed outside the app.
public struct DriverInstall: Sendable {
    /// The driver's bundle, inside the app and where macOS looks for it.
    public static let bundleName = "WavelaneAudio.driver"

    /// Where the audio service looks for drivers.
    public var folder = "/Library/Audio/Plug-Ins/HAL"
    /// Who the installed driver belongs to.
    public var owner = "root:wheel"
    /// The audio service looks for drivers only when it starts, so it is
    /// started again. Sound stops for about a second and comes back by itself.
    public var restartAudio = "/usr/bin/killall coreaudiod || true"

    public init() {}

    init(folder: String, owner: String, restartAudio: String) {
        self.folder = folder
        self.owner = owner
        self.restartAudio = restartAudio
    }

    private var installed: String { "\(folder)/\(Self.bundleName)" }

    /// Copies the driver at `source` beside the installed one and swaps the
    /// two only when the copy is whole, so a failure leaves the old driver.
    /// The copy drops the mark of a download: the app it comes from has
    /// already been checked by macOS.
    public func installScript(from source: String) -> String {
        let incoming = Self.quoted(installed + ".incoming")
        let place = Self.quoted(installed)
        return [
            "/bin/mkdir -p \(Self.quoted(folder))",
            "/bin/rm -rf \(incoming)",
            "{ /usr/bin/ditto \(Self.quoted(source)) \(incoming) && /usr/bin/xattr -dr com.apple.quarantine \(incoming) && /usr/sbin/chown -R \(owner) \(incoming) || { /bin/rm -rf \(incoming); exit 1; }; }",
            "/bin/rm -rf \(place)",
            "/bin/mv \(incoming) \(place)",
            "{ \(restartAudio); }",
        ].joined(separator: " && ")
    }

    /// Takes the driver away, and the record of the installer package that
    /// early builds used.
    public var removeScript: String {
        [
            "/bin/rm -rf \(Self.quoted(installed))",
            "{ /usr/sbin/pkgutil --forget dev.wavelane.driver.pkg >/dev/null 2>&1 || true; }",
            "{ \(restartAudio); }",
        ].joined(separator: " && ")
    }

    /// One word for the shell, whatever is in it.
    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The AppleScript that runs `script`. As an administrator, macOS shows
    /// its own password window with `prompt` in it.
    public static func appleScript(running script: String, asAdministrator: Bool, prompt: String) -> String {
        func literal(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let command = "do shell script \(literal(script))"
        return asAdministrator ? "\(command) with prompt \(literal(prompt)) with administrator privileges" : command
    }
}
