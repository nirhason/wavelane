import Foundation
@testable import MenuBarApp
import Testing

@MainActor @Suite struct AlertVolumeTests {
    @MainActor private final class Mac {
        var value: Float? = 0.4
        var writes: [Float] = []
        var previews = 0
        var store: AlertVolume.Store {
            AlertVolume.Store(
                read: { self.value },
                write: { self.writes.append($0); self.value = $0 },
                preview: { self.previews += 1 }
            )
        }
    }

    @Test func itShowsWhatMacOSHas() {
        let mac = Mac()
        let volume = AlertVolume(store: mac.store)
        #expect(volume.state == nil)
        volume.refresh()
        #expect(volume.state?.level == 0.4)
        mac.value = nil
        volume.refresh()
        #expect(volume.state == nil)
        #expect(mac.writes.isEmpty)
    }

    @Test func draggingEndsWithTheLastOneAndIsHeardOnce() {
        let mac = Mac()
        let volume = AlertVolume(store: mac.store)
        for step in 1...50 { volume.set(Float(step) / 100, final: false) }
        volume.set(0.5)
        #expect(mac.value == 0.5)
        #expect(mac.writes.count < 50)
        #expect(mac.previews == 1)
        volume.set(7)
        #expect(mac.value == 1)
    }

    @Test func silenceGoesBackToWhatItWasEvenAfterAnotherLaunch() throws {
        let suite = "AlertVolumeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = Mac()
        let volume = AlertVolume(store: mac.store, defaults: defaults)
        volume.refresh()
        volume.setMuted(true)
        #expect(mac.value == 0)
        #expect(volume.state?.muted == true)
        let later = AlertVolume(store: mac.store, defaults: defaults)
        later.refresh()
        later.setMuted(false)
        #expect(mac.value == 0.4)
    }

    /// Silenced in System Settings, so that this app never knew a level.
    @Test func unmutingWithNothingToGoBackToIsHeard() {
        let mac = Mac()
        mac.value = 0
        let volume = AlertVolume(store: mac.store)
        volume.refresh()
        volume.setMuted(false)
        #expect(mac.value == 0.5)
    }
}
