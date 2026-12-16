@testable import AudioEngine
import Foundation
import Testing

/// Safe Mode: two launches in a row that never got as far as running
/// properly, and the third touches no sound.
@Suite struct LaunchGuardTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("launch-guard-tests-\(UUID().uuidString)", isDirectory: true)

    private var guardian: LaunchGuard { LaunchGuard(directory: directory) }

    @Test func aFirstLaunchIsNormal() {
        #expect(!guardian.begin())
    }

    @Test func oneUnfinishedLaunchIsNotEnough() {
        _ = guardian.begin()
        #expect(!guardian.begin())
    }

    @Test func twoUnfinishedLaunchesInARowStartSafeMode() {
        _ = guardian.begin()
        _ = guardian.begin()
        #expect(guardian.begin())
        // And it stays that way for as long as launches keep failing.
        #expect(guardian.begin())
    }

    @Test func aLaunchThatRanProperlyClearsTheCount() {
        _ = guardian.begin()
        _ = guardian.begin()
        guardian.markHealthy()
        #expect(!guardian.begin())
        #expect(!guardian.begin())
        #expect(guardian.begin())
    }

    @Test func aFileThatCannotBeReadNeverStopsTheApp() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("launch.json"))
        #expect(!guardian.begin())
        // The count starts again from this launch.
        #expect(!guardian.begin())
        #expect(guardian.begin())
    }

    @Test func aCountOutOfRangeIsNotTrusted() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"unfinishedLaunches": -7}"#.utf8).write(to: directory.appendingPathComponent("launch.json"))
        #expect(!guardian.begin())
    }
}
