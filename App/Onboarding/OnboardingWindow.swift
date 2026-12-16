import AppKit
import AudioEngine
import Combine
import SwiftUI

/// The two permissions the app can use, why, and where each one stands.
struct PermissionsView: View {
    let model: MixerModel
    let onDone: () -> Void

    @State private var accessibilityGranted = AccessibilityPermission.isGranted
    @State private var accessibilityAsked = false
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Permissions")
                    .font(.title2.weight(.semibold))
                Text("Nothing is recorded or sent anywhere. Audio only passes through on its way to your speakers.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            PermissionCard(
                symbol: "waveform", title: "Audio access",
                explanation: "Some outputs, like a display's speakers, have no volume control of their own. To give them one, the app captures what plays to them and plays it back quieter. macOS asks before any app may do that.",
                status: audioStatus
            ) {
                switch model.snapshot.capturePermission {
                case .notRequested:
                    Button("Allow Audio Access…") { model.send(.requestCapturePermission) }
                        .buttonStyle(.glassProminent)
                case .requesting:
                    Button("Allow Audio Access…") {}
                        .buttonStyle(.glass)
                        .disabled(true)
                case .denied:
                    HStack {
                        Button("Open System Settings") { open("Privacy_AudioCapture") }
                            .buttonStyle(.glass)
                        Button("Check Again") { model.send(.requestCapturePermission) }
                            .buttonStyle(.glass)
                    }
                case .granted:
                    EmptyView()
                }
            }

            PermissionCard(
                symbol: "keyboard", title: "Volume keys",
                explanation: "Optional. Lets the keyboard's volume and mute keys control those outputs too. macOS files this under Accessibility because it means seeing key presses; the app looks only at the volume keys.",
                status: accessibilityStatus
            ) {
                if !accessibilityGranted {
                    if accessibilityAsked {
                        Button("Open System Settings") { open("Privacy_Accessibility") }
                            .buttonStyle(.glass)
                    } else {
                        Button("Allow Volume Keys…") {
                            AccessibilityPermission.prompt()
                            accessibilityAsked = true
                        }
                        .buttonStyle(.glass)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onReceive(refresh) { _ in accessibilityGranted = AccessibilityPermission.isGranted }
    }

    private var audioStatus: PermissionCard<AnyView>.Status {
        switch model.snapshot.capturePermission {
        case .granted: .granted
        case .denied: .denied
        case .requesting: .waiting
        case .notRequested: .notAsked
        }
    }

    private var accessibilityStatus: PermissionCard<AnyView>.Status {
        accessibilityGranted ? .granted : (accessibilityAsked ? .waiting : .notAsked)
    }

    private func open(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }
}

struct PermissionCard<Actions: View>: View {
    enum Status {
        case granted, notAsked, waiting, denied

        var label: String {
            switch self {
            case .granted: "Granted"
            case .notAsked: "Not yet asked"
            case .waiting: "Waiting"
            case .denied: "Denied"
            }
        }

        var symbol: String {
            switch self {
            case .granted: "checkmark.circle.fill"
            case .notAsked: "circle.dashed"
            case .waiting: "clock"
            case .denied: "xmark.circle.fill"
            }
        }

        var color: Color {
            switch self {
            case .granted: .green
            case .denied: .red
            case .notAsked, .waiting: .secondary
            }
        }
    }

    let symbol: String
    let title: String
    let explanation: String
    let status: PermissionCard<AnyView>.Status
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.title3)
                    .frame(width: 26)
                Text(title)
                    .font(.headline)
                Spacer()
                Label(status.label, systemImage: status.symbol)
                    .font(.subheadline)
                    .foregroundStyle(status.color)
            }
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            actions
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

/// Shows the permissions window: once on first launch, and from the gear menu.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shownKey = "onboardingShown"

    private let model: MixerModel
    private(set) var window: NSWindow?

    init(model: MixerModel) {
        self.model = model
    }

    func showIfFirstLaunch() {
        guard !UserDefaults.standard.bool(forKey: Self.shownKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.shownKey)
        show()
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        window.center()
        // A menu-bar app is rarely the active app, and macOS may decline to
        // activate it; bring the window forward either way.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: PermissionsView(model: model) { [weak self] in
            self?.window?.close()
        })
        let window = NSWindow(contentViewController: hosting)
        window.title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Wavelane"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    /// Made afresh next time: a window that is kept goes on asking macOS
    /// about the permissions every second, unseen.
    func windowWillClose(_ notification: Notification) {
        let closing = window
        window = nil
        DispatchQueue.main.async {
            closing?.delegate = nil
            // AppKit may hold on to the window itself; what works is in here.
            closing?.contentViewController = nil
        }
    }
}
