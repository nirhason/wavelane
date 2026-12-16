import Foundation

/// Counts launches that never got as far as running properly, for Safe Mode.
///
/// Every launch adds one to a small file; a launch that has run for a
/// while, or that the user quit, sets it back to none. Two in a row that
/// did neither (the app crashed or hung while starting) and the next
/// launch is told to touch no sound at all, so that a session that brings
/// the app down cannot do it at every start.
///
/// The file is beside the settings but apart from them: the settings may
/// be what is wrong.
public struct LaunchGuard: Sendable {
    /// Unfinished launches in a row before Safe Mode.
    public static let limit = 2
    /// How long a launch has to run to count as a good one.
    public static let healthyAfter: Duration = .seconds(20)

    private struct Record: Codable {
        var unfinishedLaunches: Int
    }

    private let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("launch.json")
    }

    /// Call once, first thing at launch. True: start in Safe Mode.
    public func begin() -> Bool {
        let before = read()
        write(before + 1)
        return before >= Self.limit
    }

    /// The launch ran properly, or was ended on purpose.
    public func markHealthy() {
        write(0)
    }

    private func read() -> Int {
        guard let data = try? Data(contentsOf: fileURL),
              let record = try? JSONDecoder().decode(Record.self, from: data) else { return 0 }
        // A number nobody could have counted to is not believed.
        return (0...1_000).contains(record.unfinishedLaunches) ? record.unfinishedLaunches : 0
    }

    private func write(_ count: Int) {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Record(unfinishedLaunches: count)).write(to: fileURL, options: .atomic)
    }
}
