import Foundation
import Testing
@testable import AudioEngine

/// The commands that put the audio driver on a Mac and take it off, run here
/// as an ordinary user against a folder of the test's own, with drivers the
/// test signs itself.
@Suite struct DriverInstallTests {
    private static let ours = "dev.wavelane.test.driver"

    private let files = FileManager.default
    private let home: URL
    private let hal: URL
    private let restarted: URL

    init() throws {
        // A folder name with a space and a quote, as a user's own may have.
        home = files.temporaryDirectory.appending(path: "Wave's lane \(UUID().uuidString)")
        hal = home.appending(path: "HAL")
        restarted = home.appending(path: "restarted")
        try files.createDirectory(at: home, withIntermediateDirectories: true)
    }

    private var install: DriverInstall {
        DriverInstall(signedBy: "identifier \"\(Self.ours)\"", folder: hal.path, owner: "\(NSUserName()):staff",
                      restartAudio: "/usr/bin/touch \(DriverInstall.quoted(restarted.path))")
    }

    private var installed: URL { hal.appending(path: DriverInstall.bundleName) }

    /// A signed driver as it lies inside the app, holding one file named `marker`.
    private func driver(holding marker: String, signedAs identifier: String = ours) throws -> URL {
        let bundle = home.appending(path: "App \(marker)/\(DriverInstall.bundleName)")
        let contents = bundle.appending(path: "Contents")
        try files.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try files.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        try files.copyItem(atPath: "/usr/bin/true", toPath: contents.appending(path: "MacOS/WavelaneAudio").path)
        try Data(marker.utf8).write(to: contents.appending(path: "Resources/\(marker)"))
        let info: [String: Any] = ["CFBundleExecutable": "WavelaneAudio", "CFBundleIdentifier": identifier, "CFBundlePackageType": "BNDL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        try #require(try run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", identifier, bundle.path]) == 0)
        return bundle
    }

    @discardableResult private func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @discardableResult private func shell(_ script: String) throws -> Int32 { try run("/bin/sh", ["-c", script]) }

    private func has(_ marker: String) -> Bool { files.fileExists(atPath: installed.appending(path: "Contents/Resources/\(marker)").path) }

    /// An old driver in place, and audio not restarted since.
    private func withAnOldDriver() throws {
        try #require(try shell(install.installScript(from: driver(holding: "old").path)) == 0)
        try files.removeItem(at: restarted)
    }

    private func nothingChanged() throws -> Bool {
        try has("old") && !files.fileExists(atPath: restarted.path)
            && files.contentsOfDirectory(atPath: hal.path) == [DriverInstall.bundleName]
    }

    @Test func installingReplacesTheWholeDriverAndRestartsAudio() throws {
        try withAnOldDriver()

        #expect(try shell(install.installScript(from: driver(holding: "new").path)) == 0)

        #expect(has("new"))
        #expect(!has("old"))
        #expect(files.fileExists(atPath: restarted.path))
        #expect(try files.contentsOfDirectory(atPath: hal.path) == [DriverInstall.bundleName])
        #expect(try run("/usr/bin/codesign", ["--verify", "--strict", installed.path]) == 0)
    }

    @Test func aCopyThatFailsLeavesTheOldDriverAndAudioAlone() throws {
        try withAnOldDriver()

        #expect(try shell(install.installScript(from: home.appending(path: "nothing here").path)) != 0)

        #expect(try nothingChanged())
    }

    @Test func aDriverSignedBySomeoneElseIsRefused() throws {
        try withAnOldDriver()

        #expect(try shell(install.installScript(from: driver(holding: "new", signedAs: "com.example.other").path)) != 0)

        #expect(try nothingChanged())
    }

    @Test func aDriverChangedAfterItWasSignedIsRefused() throws {
        try withAnOldDriver()
        let source = try driver(holding: "new")
        try Data("changed".utf8).write(to: source.appending(path: "Contents/Resources/new"))

        #expect(try shell(install.installScript(from: source.path)) != 0)

        #expect(try nothingChanged())
    }

    @Test func nobodyElseCanReachTheCopyWhileItIsChecked() throws {
        let script = install.installScript(from: try driver(holding: "new").path)
        let staging = DriverInstall.quoted(hal.appending(path: ".wavelane-incoming").path)

        // The folder is made for its owner alone before anything is copied
        // into it, and the check comes after the copy has its final owner.
        let made = try #require(script.range(of: "/bin/mkdir -m 700 \(staging)"))
        let copied = try #require(script.range(of: "/usr/bin/ditto"))
        let owned = try #require(script.range(of: "/usr/sbin/chown -R"))
        let checked = try #require(script.range(of: "/usr/bin/codesign --verify --strict"))
        let placed = try #require(script.range(of: "/bin/mv"))
        #expect(made.upperBound <= copied.lowerBound)
        #expect(copied.upperBound <= owned.lowerBound)
        #expect(owned.upperBound <= checked.lowerBound)
        #expect(checked.upperBound <= placed.lowerBound)
    }

    @Test func theInstalledCopyCanBeChangedOnlyByItsOwner() throws {
        let source = try driver(holding: "new")
        try files.setAttributes([.posixPermissions: 0o777], ofItemAtPath: source.appending(path: "Contents/MacOS/WavelaneAudio").path)
        try files.setAttributes([.posixPermissions: 0o777], ofItemAtPath: source.appending(path: "Contents").path)

        #expect(try shell(install.installScript(from: source.path)) == 0)

        let program = try files.attributesOfItem(atPath: installed.appending(path: "Contents/MacOS/WavelaneAudio").path)
        let folder = try files.attributesOfItem(atPath: installed.appending(path: "Contents").path)
        #expect(program[.posixPermissions] as? Int == 0o755)
        #expect(folder[.posixPermissions] as? Int == 0o755)
    }

    @Test func theInstalledCopyIsNotMarkedAsDownloaded() throws {
        let source = try driver(holding: "new")
        let mark = ["-w", "com.apple.quarantine", "0081;00000000;Safari;", source.appending(path: "Contents/Resources/new").path]
        try #require(try run("/usr/bin/xattr", mark) == 0)

        #expect(try shell(install.installScript(from: source.path)) == 0)

        #expect(has("new"))
        #expect(try run("/usr/bin/xattr", ["-p", "com.apple.quarantine", installed.appending(path: "Contents/Resources/new").path]) != 0)
    }

    @Test func removingTakesTheDriverAwayAndRestartsAudio() throws {
        try withAnOldDriver()

        #expect(try shell(install.removeScript) == 0)

        #expect(!files.fileExists(atPath: installed.path))
        #expect(files.fileExists(atPath: restarted.path))
    }

    @Test func theCommandsArriveWholeThroughAppleScript() throws {
        let script = DriverInstall.appleScript(running: install.installScript(from: try driver(holding: "new").path),
                                               asAdministrator: false, prompt: "A \"prompt\"")

        #expect(try run("/usr/bin/osascript", ["-e", script]) == 0)

        #expect(has("new"))
    }

    @Test func onAMacItAsksForAnAdministratorAndGoesToTheSystemFolder() {
        let ours = DriverInstall(signedBy: DriverInstall.requirement(identifier: "dev.wavelane.driver", team: "ABCDE12345"))
        let script = DriverInstall.appleScript(running: ours.removeScript, asAdministrator: true, prompt: "Remove")

        #expect(script.contains("/Library/Audio/Plug-Ins/HAL/WavelaneAudio.driver"))
        #expect(script.hasSuffix("with prompt \"Remove\" with administrator privileges"))
        let install = ours.installScript(from: "/x")
        #expect(install.contains("root:wheel"))
        #expect(install.contains(#"anchor apple generic and identifier "dev.wavelane.driver" and certificate leaf[subject.OU] = "ABCDE12345""#))
    }
}
