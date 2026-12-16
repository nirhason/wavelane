import Foundation
@testable import MenuBarApp
import Testing

@Suite struct ProblemReportTests {
    private let facts = ["Wavelane 1.0 (1)", "macOS 26.1.0", "Mac16,10"]

    @Test func theReportHoldsTheFactsAndTheLog() {
        #expect(ProblemReport.text(facts: facts, log: "a line\n") == "Wavelane 1.0 (1)\nmacOS 26.1.0\nMac16,10\n\nLog:\na line\n")
        #expect(ProblemReport.text(facts: facts, log: "").hasSuffix("(empty)\n"))
    }

    /// The versions and the kind of Mac say nothing about whose it is.
    @Test func theFactsDoNotNameTheUserOrTheMac() {
        let text = ProblemReport.facts().joined(separator: " ")
        #expect(ProblemReport.facts().count == 3)
        #expect(text.contains("macOS "))
        #expect(!text.contains(NSUserName()))
        // Not `ProcessInfo.hostName`, which looks the name up on the network.
        var name = [CChar](repeating: 0, count: 256)
        #expect(gethostname(&name, name.count - 1) == 0)
        let host = String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        #expect(host.isEmpty || !text.contains(host))
    }

    @Test func theIssueAsksTheQuestionsAndLeavesTheLogOut() throws {
        let url = ProblemReport.issue(facts: facts)
        #expect(url.absoluteString.hasPrefix(ProjectLinks.repository.absoluteString + "/issues/new?body="))
        let body = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value)
        #expect(body.contains("What happened?"))
        #expect(body.contains("macOS 26.1.0"))
        #expect(!body.contains("Log:"))
        #expect(url.absoluteString.count < 2_000)
    }

    @Test func theFileIsWrittenAndWrittenAgain() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try ProblemReport.write("one", in: directory)
        let file = try ProblemReport.write("two", in: directory)
        #expect(try String(contentsOf: file, encoding: .utf8) == "two")
    }
}
