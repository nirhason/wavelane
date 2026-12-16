import SwiftUI

/// Shows the whole report before anything is done with it.
struct ProblemReportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var text = ProblemReport.text()
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Report a Problem").font(.headline)
            Text("This is the whole report: the versions, the kind of Mac and what Wavelane did. It holds no sound, and no names of apps or devices.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ReportText(text: text)
                .clipShape(.rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
                .accessibilityLabel("The report")
            Text(failure ?? "Continue opens a new report on GitHub in your browser, and shows this file in Finder to drag into it. Reports on GitHub are public, and you need a GitHub account.")
                .font(.callout).foregroundStyle(failure == nil ? Color.secondary : Color.red)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Show File Only") { if reveal() { dismiss() } }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Continue on GitHub") {
                    guard reveal() else { return }
                    openURL(ProblemReport.issue())
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
    }

    private func reveal() -> Bool {
        do {
            NSWorkspace.shared.activateFileViewerSelecting([try ProblemReport.write(text)])
            return true
        } catch {
            failure = "The report could not be saved: \(error.localizedDescription)"
            return false
        }
    }
}

/// `Text` is slow with a log of two megabytes.
private struct ReportText: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            view.textContainerInset = NSSize(width: 6, height: 8)
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}
