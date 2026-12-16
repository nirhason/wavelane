import Foundation
import Observation

/// What looks for updates and installs them. `SparkleUpdateService` in the
/// app; a stand-in in tests and in development.
@MainActor
protocol UpdateService: AnyObject {
    var checksAutomatically: Bool { get set }
    var lastCheck: Date? { get }
    var onEvent: (UpdateEvent) -> Void { get set }
    /// Opens the update window, in front: the user asked.
    func check()
}

enum UpdateEvent: Equatable {
    /// There is a newer version, and the user has not said no to it.
    case found(UpdateVersion)
    /// There is none, or the user chose to skip it.
    case nothing
    /// A check has ended, whatever came of it.
    case finished
}

struct UpdateVersion: Equatable {
    /// What people see: "1.1".
    var name: String
    /// What says which of two is newer.
    var build: String

    /// "10" is newer than "9", and "6.1" than "6".
    func isNewer(than running: String) -> Bool {
        !build.isEmpty && !running.isEmpty && build.compare(running, options: .numeric) == .orderedDescending
    }
}

/// What the settings window, the menu and the menu-bar icon show about
/// updates. A version that was found waits here, quietly, until the user
/// opens it.
@MainActor @Observable
final class Updates {
    private(set) var waiting: UpdateVersion?
    private(set) var lastCheck: Date?
    private(set) var checksAutomatically: Bool
    /// For the menu-bar icon, which is outside SwiftUI.
    @ObservationIgnored var onChange: () -> Void = {}
    /// The update window is about to open; the panel would cover it.
    @ObservationIgnored var onCheck: () -> Void = {}

    @ObservationIgnored private let service: UpdateService
    @ObservationIgnored private let defaults: UserDefaults?
    private static let nameKey = "waitingUpdateName", buildKey = "waitingUpdateBuild"

    /// `defaults` nil: remembers nothing, for development.
    init(service: UpdateService, defaults: UserDefaults?, runningBuild: String) {
        self.service = service
        self.defaults = defaults
        lastCheck = service.lastCheck
        checksAutomatically = service.checksAutomatically
        // The next check may be a day away. What was found before the app
        // was last quit is still there, unless it has been installed since.
        if let name = defaults?.string(forKey: Self.nameKey), let build = defaults?.string(forKey: Self.buildKey) {
            let remembered = UpdateVersion(name: name, build: build)
            if remembered.isNewer(than: runningBuild) { waiting = remembered } else { remember(nil) }
        }
        service.onEvent = { [weak self] in self?.take($0) }
    }

    func check() {
        onCheck()
        service.check()
    }

    func setChecksAutomatically(_ on: Bool) {
        service.checksAutomatically = on
        refresh()
    }

    func refresh() {
        lastCheck = service.lastCheck
        checksAutomatically = service.checksAutomatically
    }

    private func take(_ event: UpdateEvent) {
        switch event {
        case .found(let version): wait(for: version)
        case .nothing: wait(for: nil)
        case .finished: break
        }
        refresh()
    }

    private func wait(for version: UpdateVersion?) {
        remember(version)
        guard waiting != version else { return }
        waiting = version
        onChange()
    }

    private func remember(_ version: UpdateVersion?) {
        defaults?.set(version?.name, forKey: Self.nameKey)
        defaults?.set(version?.build, forKey: Self.buildKey)
    }
}
