import AppKit
import AudioEngine

/// Where the project lives. Kept in one place: the repository is made when
/// the first version is released.
enum ProjectLinks {
    static let repository = URL(string: "https://github.com/nirhason/wavelane")!
    static let sponsors = URL(string: "https://github.com/sponsors/nirhason")!
}

/// What a user sends when something does not work: a few facts about the Mac
/// and the app's log. It is written to a file that the user attaches to an
/// issue on GitHub. The app itself sends nothing.
enum ProblemReport {
    /// `~/Library/Logs/Wavelane`, where Console looks too.
    static var logDirectory: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return library.appendingPathComponent("Logs/\(appName)", isDirectory: true)
    }

    private static var appName: String { info("CFBundleName") ?? "Wavelane" }

    private static func info(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }

    /// The versions and the kind of Mac. Never its name, serial number or user.
    static func facts() -> [String] {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return [
            "\(appName) \(info("CFBundleShortVersionString") ?? "?") (\(info("CFBundleVersion") ?? "?"))",
            "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
            macModel,
        ]
    }

    private static var macModel: String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "Mac" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func text(facts: [String] = facts(), log: String = LogFile.shared.contents()) -> String {
        facts.joined(separator: "\n") + "\n\nLog:\n" + (log.isEmpty ? "(empty)\n" : log)
    }

    /// A new issue with the questions already in it. The log is not in the
    /// address: it would be too long, and the user should choose to add it.
    static func issue(facts: [String] = facts()) -> URL {
        let body = """
        **What happened?**


        **What did you expect?**


        **Which speakers, headphones or monitor was it?**


        \(facts.joined(separator: " · "))

        _Please drag the report file that is shown in Finder into this box._
        """
        return ProjectLinks.repository.appending(path: "issues/new").appending(queryItems: [URLQueryItem(name: "body", value: body)])
    }

    /// Beside the log, and not in Downloads or on the Desktop, for which
    /// macOS would ask for a permission.
    static func write(_ text: String, in directory: URL = logDirectory) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(appName) Report.txt")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}
