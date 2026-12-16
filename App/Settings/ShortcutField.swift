import SwiftUI

/// A shortcut as it is printed on the keys.
struct ShortcutLabel: View {
    let shortcut: KeyShortcut

    var body: some View {
        HStack(spacing: 2) {
            if !shortcut.modifiers.isEmpty { Text(shortcut.modifiers.symbols) }
            switch shortcut.key {
            case let .volume(key): Image(systemName: key.symbol).imageScale(.small)
            case let .code(code): Text(KeyNames.name(of: code))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortcut.spoken)
    }
}

/// Shows a shortcut; a click makes the next keys pressed the new one.
struct ShortcutField: View {
    let action: ShortcutAction
    let shortcuts: Shortcuts

    private var isRecording: Bool { shortcuts.recording == action }

    var body: some View {
        HStack(spacing: 6) {
            if shortcuts[action] != action.standard, !isRecording {
                Button("Use the standard shortcut", systemImage: "arrow.uturn.backward") {
                    shortcuts.restoreStandard(action)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Back to \(action.standard.spoken)")
            }
            Button {
                if isRecording { shortcuts.cancelRecording() } else { shortcuts.record(action) }
            } label: {
                Group {
                    if isRecording {
                        Text("Press the keys…").foregroundStyle(.secondary)
                    } else if let shortcut = shortcuts[action] {
                        ShortcutLabel(shortcut: shortcut)
                    } else {
                        Text("None").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 116, height: 24)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isRecording ? Color.accentColor : .clear, lineWidth: 2)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Shortcut for \(action.title)")
            .accessibilityValue(isRecording ? "Press the keys" : shortcuts[action]?.spoken ?? "None")
        }
    }
}
