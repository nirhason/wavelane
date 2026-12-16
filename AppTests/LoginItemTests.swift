@testable import MenuBarApp
import Testing

/// "Open at Login": the switch shows what the system says, never a guess.
@MainActor @Suite struct LoginItemTests {
    final class FakeService: LoginItemService {
        var isRegistered = false
        var fails = false
        var calls: [String] = []

        func register() throws {
            calls.append("register")
            if fails { throw Failure() }
            isRegistered = true
        }

        func unregister() throws {
            calls.append("unregister")
            if fails { throw Failure() }
            isRegistered = false
        }

        struct Failure: Error {}
    }

    @Test func itStartsAsTheSystemHasIt() {
        let service = FakeService()
        service.isRegistered = true
        #expect(LoginItem(service: service).isOn)
    }

    @Test func turningItOnRegistersAndOffUnregisters() {
        let service = FakeService()
        let item = LoginItem(service: service)
        item.set(true)
        #expect(item.isOn && service.calls == ["register"])
        item.set(false)
        #expect(!item.isOn && service.calls == ["register", "unregister"])
    }

    @Test func askingForWhatItAlreadyIsDoesNothing() {
        let service = FakeService()
        let item = LoginItem(service: service)
        item.set(false)
        #expect(service.calls.isEmpty)
    }

    /// The system may refuse (the user removed it in System Settings and
    /// it must be allowed there again): the switch stays where it really is.
    @Test func aRefusalLeavesTheSwitchWhereItIs() {
        let service = FakeService()
        service.fails = true
        let item = LoginItem(service: service)
        item.set(true)
        #expect(!item.isOn)
        #expect(item.lastError != nil)
    }

    @Test func itNoticesAChangeMadeInSystemSettings() {
        let service = FakeService()
        let item = LoginItem(service: service)
        service.isRegistered = true
        item.refresh()
        #expect(item.isOn)
    }
}
