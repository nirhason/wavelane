import AudioEngine
import Foundation
import Testing
@testable import MenuBarApp

@Suite struct CorrectionImportTests {
    private func file(_ name: String, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @Test func aFileBecomesACorrectionNamedAfterIt() throws {
        let url = try file("HD 650 ParametricEQ.txt", Data("Preamp: -3 dB\nFilter 1: ON PK Fc 100 Hz Gain 2 dB Q 1".utf8))
        let correction = try CorrectionImport.read(url)
        #expect(correction.name == "HD 650")
        #expect(correction.filters.count == 1)
    }

    @Test func somethingElseIsRefused() throws {
        let huge = try file("a.txt", Data(repeating: 65, count: CorrectionFile.sizeLimit + 1))
        #expect(throws: CorrectionFile.Problem.notACorrection) { try CorrectionImport.read(huge) }
        let empty = try file("b.txt", Data())
        #expect(throws: CorrectionFile.Problem.notACorrection) { try CorrectionImport.read(empty) }
        let gone = URL(fileURLWithPath: "/nowhere/c.txt")
        #expect(throws: CorrectionFile.Problem.unreadable) { try CorrectionImport.read(gone) }
    }
}
