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

    /// What the driver's signature must say for it to be installed.
    public var requirement: String

    /// A driver with this identifier, signed by this team of Apple developers.
    public static func requirement(identifier: String, team: String) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    public init(signedBy requirement: String) {
        self.requirement = requirement
    }

    init(signedBy requirement: String, folder: String, owner: String, restartAudio: String) {
        self.requirement = requirement
        self.folder = folder
        self.owner = owner
        self.restartAudio = restartAudio
    }

    private var installed: String { "\(folder)/\(Self.bundleName)" }

    /// Copies the driver at `source` into a folder that only an administrator
    /// can reach, checks there that the copy is whole and signed as
    /// `requirement` says, and only then puts it in the old one's place. The
    /// app's own folder can be written to by anyone using the Mac, so what is
    /// trusted is the copy, never the original; a failure leaves the old
    /// driver. The copy drops the mark of a download: it has just been checked.
    public func installScript(from source: String) -> String {
        let staging = Self.quoted("\(folder)/.wavelane-incoming")
        let incoming = Self.quoted("\(folder)/.wavelane-incoming/\(Self.bundleName)")
        let place = Self.quoted(installed)
        let copyAndCheck = [
            "/usr/bin/ditto \(Self.quoted(source)) \(incoming)",
            "/usr/sbin/chown -R \(owner) \(staging)",
            // No access lists, and nobody but the owner may write.
            "/bin/chmod -RN \(incoming)",
            "/bin/chmod -R u=rwX,go=rX \(incoming)",
            "/usr/bin/codesign --verify --strict -R \(Self.quoted("=" + requirement)) \(incoming)",
            "/usr/bin/xattr -dr com.apple.quarantine \(incoming)",
        ].joined(separator: " && ")
        return [
            "/bin/mkdir -p \(Self.quoted(folder))",
            "/bin/rm -rf \(staging)",
            "/bin/mkdir -m 700 \(staging)",
            "{ \(copyAndCheck) || { /bin/rm -rf \(staging); exit 1; }; }",
            "/bin/rm -rf \(place)",
            "/bin/mv \(incoming) \(place)",
            "/bin/rmdir \(staging)",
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
