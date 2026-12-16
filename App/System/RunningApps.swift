import AppKit

/// Which apps are open, kept current as they open and close.
@MainActor
final class RunningApps {
    private(set) var identifiers: Set<String> = []
    var onChange: () -> Void = {}
    private var observation: NSKeyValueObservation?

    init() {
        refresh()
        // Watched by value, not by the launch notifications: those leave out
        // apps that live in the menu bar only.
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func refresh() {
        let now = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        guard now != identifiers else { return }
        identifiers = now
        onChange()
    }
}
