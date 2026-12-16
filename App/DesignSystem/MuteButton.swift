import SwiftUI

/// The speaker or microphone left of a slider. Muted, it is red on a red
/// tint: silence that was asked for must not be mistaken for a fault.
struct MuteButton: View {
    /// What it mutes, for VoiceOver: "Output", an app's name.
    let name: String
    let symbol: String
    let muted: Bool
    var size: CGFloat = 13
    var prominent = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: 24, height: 22)
                .background(Clear.muted.opacity(muted ? 0.2 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .foregroundStyle(muted ? AnyShapeStyle(Clear.muted) : AnyShapeStyle(prominent ? Color.primary : Clear.quiet))
        .help(muted ? "Muted. Click to unmute" : "Mute")
        .accessibilityLabel(muted ? "Unmute \(name)" : "Mute \(name)")
    }
}
