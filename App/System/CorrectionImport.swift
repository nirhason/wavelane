import AppKit
import AudioEngine
import UniformTypeIdentifiers

/// Brings in a headphone correction from a file the user picks.
enum CorrectionImport {
    /// The text of a file that could not be used, for people.
    static func explanation(_ problem: CorrectionFile.Problem) -> String {
        switch problem {
        case .notACorrection: "There are no equalizer settings in this file."
        case .unsupportedFilter: "This file uses a kind of filter Wavelane does not have. Look for the version called ParametricEQ."
        case .tooManyFilters: "This file has more than \(HeadphoneCorrection.filterLimit) filters, the most Wavelane can use."
        case .unreadable: "Part of this file could not be read."
        }
    }

    static func read(_ url: URL) throws(CorrectionFile.Problem) -> HeadphoneCorrection {
        // Never the whole of some huge file picked by mistake.
        guard let file = try? FileHandle(forReadingFrom: url) else { throw .unreadable }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: CorrectionFile.sizeLimit + 1) else { throw .notACorrection }
        guard data.count <= CorrectionFile.sizeLimit, let text = String(data: data, encoding: .utf8) else {
            throw .notACorrection
        }
        return try CorrectionFile.read(text, name: CorrectionFile.name(ofFile: url.lastPathComponent))
    }

    /// Asks for a file. nil when the user thinks better of it.
    @MainActor static func chooseFile() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a ParametricEQ file for your headphones"
        panel.prompt = "Import"
        return panel.runModal() == .OK ? panel.url : nil
    }
}
