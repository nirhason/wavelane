import Observation
import ServiceManagement

/// What the system offers for starting the app at login.
@MainActor
protocol LoginItemService: AnyObject {
    var isRegistered: Bool { get }
    func register() throws
    func unregister() throws
}

/// The app itself as a login item (System Settings › General › Login Items).
@MainActor
final class SystemLoginItemService: LoginItemService {
    var isRegistered: Bool { SMAppService.mainApp.status == .enabled }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

/// The "Open at Login" switch. It shows what the system says, never what
/// was last asked for: the user can change it in System Settings, and the
/// system can refuse.
@MainActor @Observable
final class LoginItem {
    private(set) var isOn: Bool
    /// Why the last change did not happen, for the log.
    private(set) var lastError: String?
    @ObservationIgnored private let service: LoginItemService

    init(service: LoginItemService) {
        self.service = service
        isOn = service.isRegistered
    }

    func set(_ on: Bool) {
        refresh()
        guard on != isOn else { return }
        do {
            if on { try service.register() } else { try service.unregister() }
            lastError = nil
        } catch {
            lastError = String(describing: error)
        }
        refresh()
    }

    /// Reads the state again, e.g. each time the menu is about to be shown.
    func refresh() {
        isOn = service.isRegistered
    }
}
