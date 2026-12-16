import AudioEngine
import SwiftUI

/// Under the output's equaliser: the correction for the headphones on it,
/// with its switch, or the way to get one.
struct CorrectionLine: View {
    static let height: CGFloat = 24

    let correction: HeadphoneCorrection?
    let onSwitch: (Bool) -> Void
    /// Opens the settings where a correction is chosen.
    let onChoose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "headphones").font(.system(size: 11)).foregroundStyle(Clear.quiet).accessibilityHidden(true)
            if let correction {
                Text("Corrected for \(correction.name)").lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Toggle("Headphone correction", isOn: Binding(get: { correction.isOn }, set: onSwitch))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .tint(Color(nsColor: .controlAccentColor))
            } else {
                Text("Headphone correction").foregroundStyle(Clear.quiet)
                Spacer(minLength: 4)
                Button("Choose…", action: onChoose).controlSize(.small)
            }
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 12)
        .frame(height: Self.height)
    }
}
