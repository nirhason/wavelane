#if DEBUG
import Foundation

/// Development aid: what the app shows about updates, without a network.
/// With `--show-update`, one waits.
@MainActor
final class SampleUpdates: UpdateService {
    var checksAutomatically = true
    var lastCheck: Date? = Date(timeIntervalSinceNow: -3 * 3600)
    var onEvent: (UpdateEvent) -> Void = { _ in }

    func check() {
        lastCheck = Date()
        onEvent(.finished)
    }

    static func make() -> Updates {
        let service = SampleUpdates()
        let updates = Updates(service: service, defaults: nil, runningBuild: "1")
        if CommandLine.arguments.contains("--show-update") { service.onEvent(.found(UpdateVersion(name: "1.1", build: "2"))) }
        return updates
    }
}
#endif
