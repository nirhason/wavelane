import AudioEngine
import Foundation
@testable import MenuBarApp
import Testing

/// What the app shows about updates, over a stand-in for Sparkle.
@MainActor @Suite struct UpdatesTests {
    final class FakeService: UpdateService {
        var checksAutomatically = true
        var lastCheck: Date?
        var onEvent: (UpdateEvent) -> Void = { _ in }
        var checks = 0
        func check() { checks += 1 }
    }

    private let service = FakeService()
    private let defaults: UserDefaults = {
        let name = "UpdatesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }()
    private let next = UpdateVersion(name: "1.1", build: "2")

    private func updates(running build: String = "1") -> Updates {
        Updates(service: service, defaults: defaults, runningBuild: build)
    }

    @Test func aVersionThatIsFoundWaitsAndSaysSoOnce() {
        let updates = updates()
        var changes = 0
        updates.onChange = { changes += 1 }
        #expect(updates.waiting == nil)
        service.onEvent(.found(next))
        service.onEvent(.found(next))
        #expect(updates.waiting == next && changes == 1)
        // Found, but nothing is opened and nothing asked for.
        #expect(service.checks == 0)
    }

    @Test func itStopsWaitingWhenThereIsNoneOrItWasSkipped() {
        let updates = updates()
        service.onEvent(.found(next))
        service.onEvent(.nothing)
        #expect(updates.waiting == nil)
        #expect(self.updates().waiting == nil)
    }

    /// A check that fails says nothing about the version found before.
    @Test func itKeepsWaitingAfterACheckThatFailed() {
        let updates = updates()
        service.onEvent(.found(next))
        service.onEvent(.finished)
        #expect(updates.waiting == next)
    }

    @Test func itStillWaitsAfterTheAppIsOpenedAgain() {
        let first = updates()
        service.onEvent(.found(next))
        _ = first
        #expect(updates().waiting == next)
    }

    @Test func itDoesNotWaitOnceItIsTheOneRunning() {
        let first = updates()
        service.onEvent(.found(next))
        _ = first
        #expect(updates(running: "2").waiting == nil)
        // And it is forgotten, not only hidden.
        #expect(updates(running: "1").waiting == nil)
    }

    @Test func buildsAreComparedAsNumbers() {
        func newer(_ a: String, _ b: String) -> Bool { UpdateVersion(name: "", build: a).isNewer(than: b) }
        #expect(newer("10", "9") && !newer("9", "10") && !newer("6", "6"))
        #expect(newer("6.1", "6") && !newer("6", "6.1"))
        #expect(!newer("", "6") && !newer("7", ""))
    }

    @Test func theSwitchAndTheLastCheckAreWhatTheServiceSays() {
        let updates = updates()
        #expect(updates.checksAutomatically && updates.lastCheck == nil)
        updates.setChecksAutomatically(false)
        #expect(!service.checksAutomatically && !updates.checksAutomatically)
        let now = Date()
        service.lastCheck = now
        service.onEvent(.finished)
        #expect(updates.lastCheck == now)
    }
}

/// Which builds can update themselves, and how those are set up.
@Suite struct UpdateSourceTests {
    private let key = Data(repeating: 7, count: 32).base64EncodedString()
    private let feed = "https://github.com/owner/name/releases/latest/download/appcast.xml"

    @Test func itTakesAnAddressAndAKey() {
        #expect(UpdateSource.isComplete(feed: feed, publicKey: key))
        #expect(UpdateSource.isComplete(feed: "http://localhost:8000/appcast.xml", publicKey: key))
        #expect(!UpdateSource.isComplete(feed: nil, publicKey: key))
        #expect(!UpdateSource.isComplete(feed: "", publicKey: key))
        #expect(!UpdateSource.isComplete(feed: feed, publicKey: nil))
        #expect(!UpdateSource.isComplete(feed: feed, publicKey: ""))
        #expect(!UpdateSource.isComplete(feed: feed, publicKey: "c2hvcnQ="))
    }

    @Test func anUnsafeAddressOrAnUnfilledOneIsNone() {
        #expect(!UpdateSource.isComplete(feed: "http://example.com/appcast.xml", publicKey: key))
        #expect(!UpdateSource.isComplete(feed: "https://github.com//releases/latest/download/appcast.xml", publicKey: key))
    }

    /// The tests run in a development build, which must have nowhere to get
    /// updates from: it would replace itself with a released version.
    @Test func aDevelopmentBuildHasNoAddress() {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        #expect(feed == "")
    }

    @Test func nothingIsInstalledUnasked() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(info["SUAllowsAutomaticUpdates"] as? Bool == false)
        #expect(info["SUAutomaticallyUpdate"] == nil)
    }

    @Test func everythingThatArrivesMustBeSigned() throws {
        let info = try #require(Bundle.main.infoDictionary)
        for key in ["SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier"] {
            #expect(info[key] as? Bool == true, "\(key)")
        }
        let key = try #require(info["SUPublicEDKey"] as? String)
        #expect(Data(base64Encoded: key)?.count == 32)
    }
}

/// What is said before the app quits to be replaced.
@Suite struct InstallNoticeTests {
    private func notice(
        control: VolumeControlKind, level: Float = 0.3, muted: Bool = false, status: SessionStatus = .running,
        safeMode: Bool = false
    ) -> InstallNotice {
        let display = DeviceInfo(
            uid: "dell", name: "DELL U2723QE", transport: .displayPort, outputChannels: 2, inputChannels: 0,
            sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true
        )
        return InstallNotice(version: "1.1", snapshot: EngineSnapshot(
            devices: [display], output: EndpointState(deviceUID: "dell", level: level, muted: muted, control: control),
            input: EndpointState(deviceUID: nil, level: 0, muted: false, control: .unavailable),
            systemOutputUID: nil, capturePermission: .granted, softwareVolumeStatus: status,
            superVolumeKeysEnabled: true, safeMode: safeMode
        ))
    }

    private func warns(_ notice: InstallNotice) -> Bool { notice.text.contains("DELL U2723QE plays at full volume") }

    @Test func itNamesTheVersionAndSaysThatTheAppQuits() {
        let notice = notice(control: .hardware)
        #expect(notice.title == "Install Wavelane 1.1 now?")
        #expect(notice.text.contains("quits"))
    }

    /// It can come up while the user types in another app.
    @Test @MainActor func returnDoesNotInstall() {
        let buttons = notice(control: .software).alert().buttons
        #expect(buttons.map(\.title) == ["Install and Reopen", "Not Now"])
        #expect(buttons.map(\.keyEquivalent) == ["", "\u{1b}"])
    }

    @Test func itWarnsOfAnOutputThatJumpsToFullVolume() {
        #expect(warns(notice(control: .software)))
        #expect(warns(notice(control: .software, level: 1, muted: true)))
        #expect(warns(notice(control: .software, status: .recovering)))
    }

    @Test func itDoesNotWarnWhenNothingJumps() {
        #expect(!warns(notice(control: .hardware)))
        #expect(!warns(notice(control: .software, level: 1)))
        #expect(!warns(notice(control: .software, status: .quarantined(reason: "test"))))
        #expect(!warns(notice(control: .software, safeMode: true)))
    }
}
