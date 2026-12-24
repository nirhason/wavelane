import Foundation
import Testing
@testable import AudioEngine

/// The commands that put the audio driver on a Mac and take it off, run here
/// as an ordinary user against a folder of the test's own.
@Suite struct DriverInstallTests {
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
        DriverInstall(folder: hal.path, owner: "\(NSUserName()):staff", restartAudio: "/usr/bin/touch \(DriverInstall.quoted(restarted.path))")
    }

    private var installed: URL { hal.appending(path: DriverInstall.bundleName) }

    /// A driver as it lies inside the app, holding one file named `marker`.
    private func driver(holding marker: String) throws -> URL {
        let bundle = home.appending(path: "App \(marker)/\(DriverInstall.bundleName)")
        let inside = bundle.appending(path: "Contents/MacOS")
        try files.createDirectory(at: inside, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: inside.appending(path: marker))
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

    private func has(_ path: String) -> Bool { files.fileExists(atPath: installed.appending(path: path).path) }

    @Test func installingReplacesTheWholeDriverAndRestartsAudio() throws {
        try run("/bin/sh", ["-c", install.installScript(from: driver(holding: "old").path)])
        try run("/bin/sh", ["-c", "/bin/rm \(DriverInstall.quoted(restarted.path))"])

        #expect(try run("/bin/sh", ["-c", install.installScript(from: driver(holding: "new").path)]) == 0)

        #expect(has("Contents/MacOS/new"))
        #expect(!has("Contents/MacOS/old"))
        #expect(files.fileExists(atPath: restarted.path))
        #expect(try files.contentsOfDirectory(atPath: hal.path) == [DriverInstall.bundleName])
    }

    @Test func aCopyThatFailsLeavesTheOldDriverAndAudioAlone() throws {
        try run("/bin/sh", ["-c", install.installScript(from: driver(holding: "old").path)])
        try run("/bin/sh", ["-c", "/bin/rm \(DriverInstall.quoted(restarted.path))"])

        #expect(try run("/bin/sh", ["-c", install.installScript(from: home.appending(path: "nothing here").path)]) != 0)

        #expect(has("Contents/MacOS/old"))
        #expect(!files.fileExists(atPath: restarted.path))
    }

    @Test func theInstalledCopyIsNotMarkedAsDownloaded() throws {
        let source = try driver(holding: "new")
        let mark = ["-w", "com.apple.quarantine", "0081;00000000;Safari;", source.appending(path: "Contents/MacOS/new").path]
        try #require(try run("/usr/bin/xattr", mark) == 0)

        try run("/bin/sh", ["-c", install.installScript(from: source.path)])

        #expect(has("Contents/MacOS/new"))
        #expect(try run("/usr/bin/xattr", ["-p", "com.apple.quarantine", installed.appending(path: "Contents/MacOS/new").path]) != 0)
    }

    @Test func removingTakesTheDriverAwayAndRestartsAudio() throws {
        try run("/bin/sh", ["-c", install.installScript(from: driver(holding: "old").path)])
        try run("/bin/sh", ["-c", "/bin/rm \(DriverInstall.quoted(restarted.path))"])

        #expect(try run("/bin/sh", ["-c", install.removeScript]) == 0)

        #expect(!files.fileExists(atPath: installed.path))
        #expect(files.fileExists(atPath: restarted.path))
    }

    @Test func theCommandsArriveWholeThroughAppleScript() throws {
        let script = DriverInstall.appleScript(running: install.installScript(from: try driver(holding: "new").path),
                                               asAdministrator: false, prompt: "A \"prompt\"")

        #expect(try run("/usr/bin/osascript", ["-e", script]) == 0)

        #expect(has("Contents/MacOS/new"))
    }

    @Test func onAMacItAsksForAnAdministratorAndGoesToTheSystemFolder() {
        let script = DriverInstall.appleScript(running: DriverInstall().removeScript, asAdministrator: true, prompt: "Remove")

        #expect(script.contains("/Library/Audio/Plug-Ins/HAL/WavelaneAudio.driver"))
        #expect(script.hasSuffix("with prompt \"Remove\" with administrator privileges"))
        #expect(DriverInstall().installScript(from: "/x").contains("root:wheel"))
    }
}
