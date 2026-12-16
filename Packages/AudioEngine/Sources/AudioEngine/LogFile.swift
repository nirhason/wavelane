import Foundation
import os

/// The app's log on disk, so that it is still there after a crash and can be
/// sent with a problem report. The system log cannot serve for that: an app
/// may read only what it wrote since it last started.
///
/// It holds exactly the lines of the system log, so `Log`'s rules apply:
/// events only, devices by their tag. Two files of at most a megabyte, which
/// is about a week.
public final class LogFile: @unchecked Sendable {
    public static let shared = LogFile()

    static let name = "Wavelane.log"
    static let olderName = "Wavelane.1.log"

    private let queue = DispatchQueue(label: "log-file", qos: .utility)
    private let limit: Int
    // Both only on the queue.
    private var directory: URL?
    private var handle: FileHandle?

    init(limit: Int = 1_000_000) { self.limit = limit }

    /// Nothing is written before this, so tests and tools leave no trace.
    /// `heading` is the first line of this run.
    public func start(in directory: URL, heading: String) {
        queue.async { [self] in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.directory = directory
            open()
            append("---- \(heading)")
        }
    }

    func write(_ level: String, _ category: String, _ text: String) {
        let time = Date()
        queue.async { [self] in
            guard directory != nil else { return }
            append("\(time.formatted(Self.timeFormat)) \(level) [\(category)] \(text)")
        }
    }

    /// Returns once everything said so far is in the file; for when the app
    /// is about to end.
    public func flush() { queue.sync {} }

    /// Everything that is kept, oldest first.
    public func contents() -> String {
        queue.sync {
            guard let directory else { return "" }
            return [Self.olderName, Self.name]
                .compactMap { try? Data(contentsOf: directory.appendingPathComponent($0)) }
                .map { String(decoding: $0, as: UTF8.self) }
                .joined()
        }
    }

    private static let timeFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)

    private func open() {
        guard let directory else { return }
        let url = directory.appendingPathComponent(Self.name)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    private func append(_ line: String) {
        // The file or its folder may have been thrown away meanwhile, and
        // the open file would go on taking lines nobody can read.
        if let url = directory?.appendingPathComponent(Self.name), !FileManager.default.fileExists(atPath: url.path) {
            try? handle?.close()
            open()
        }
        if let size = try? handle?.offset(), size >= limit { turnOver() }
        try? handle?.write(contentsOf: Data((line + "\n").utf8))
    }

    private func turnOver() {
        guard let directory else { return }
        try? handle?.close()
        let older = directory.appendingPathComponent(Self.olderName)
        try? FileManager.default.removeItem(at: older)
        try? FileManager.default.moveItem(at: directory.appendingPathComponent(Self.name), to: older)
        open()
    }
}

/// One part of the app's log: to the system log, and to the file on disk.
/// A line is public as a whole. What may not be read by others must not be
/// in it in the first place; see `Log`.
public struct LogChannel: Sendable {
    private let logger: Logger
    private let category: String

    public init(category: String) {
        logger = Logger(subsystem: Log.subsystem, category: category)
        self.category = category
    }

    public func notice(_ text: String) {
        logger.notice("\(text, privacy: .public)")
        LogFile.shared.write("notice", category, text)
    }

    public func error(_ text: String) {
        logger.error("\(text, privacy: .public)")
        LogFile.shared.write("error ", category, text)
    }
}
