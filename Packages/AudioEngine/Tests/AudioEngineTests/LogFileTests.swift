@testable import AudioEngine
import Foundation
import Testing

@Suite struct LogFileTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("log-file-tests-\(UUID().uuidString)", isDirectory: true)

    @Test func nothingIsWrittenBeforeItIsStarted() {
        let file = LogFile()
        file.write("notice", "engine", "early")
        #expect(file.contents().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func linesAreThereAfterAnotherLaunch() {
        let first = LogFile()
        first.start(in: directory, heading: "one")
        first.write("error ", "engine", "something broke")
        _ = first.contents()
        let second = LogFile()
        second.start(in: directory, heading: "two")
        second.write("notice", "keys", "listening")
        let lines = second.contents().split(separator: "\n")
        #expect(lines.count == 4)
        #expect(lines[0] == "---- one")
        #expect(lines[1].hasSuffix("error  [engine] something broke"))
        #expect(lines[2] == "---- two")
        #expect(lines[3].hasSuffix("notice [keys] listening"))
    }

    @Test func itNeverGrowsPastTwoFilesAndKeepsTheNewest() throws {
        let file = LogFile(limit: 2_000)
        file.start(in: directory, heading: "run")
        for number in 0..<500 { file.write("notice", "engine", "line \(number)") }
        let contents = file.contents()
        #expect(contents.utf8.count < 4_200)
        #expect(contents.contains("line 499\n"))
        #expect(!contents.contains("line 0\n"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
    }

    @Test func itGoesOnAfterItsFolderIsThrownAway() throws {
        let file = LogFile()
        file.start(in: directory, heading: "run")
        file.write("notice", "engine", "before")
        file.flush()
        try FileManager.default.removeItem(at: directory)
        file.write("notice", "engine", "after")
        #expect(file.contents().hasSuffix("[engine] after\n"))
    }

    /// It is the user's alone.
    @Test func otherUsersCannotReadIt() throws {
        let file = LogFile()
        file.start(in: directory, heading: "run")
        _ = file.contents()
        let path = directory.appendingPathComponent(LogFile.name).path
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        #expect(mode == 0o600)
    }
}
