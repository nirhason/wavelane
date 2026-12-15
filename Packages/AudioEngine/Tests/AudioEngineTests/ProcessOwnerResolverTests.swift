@testable import AudioEngine
import Foundation
import Testing

/// Which app a process plays for, with the system's answers scripted.
@Suite struct ProcessOwnerResolverTests {
    static let safari = ProcessOwnerResolver.App(bundleID: "com.apple.Safari", name: "Safari")
    static let terminal = ProcessOwnerResolver.App(bundleID: "com.apple.Terminal", name: "Terminal")

    private func resolver(
        apps: [Int32: ProcessOwnerResolver.App] = [100: safari, 400: terminal],
        responsible: [Int32: Int32] = [:], parents: [Int32: Int32] = [:], names: [Int32: String] = [:]
    ) -> ProcessOwnerResolver {
        ProcessOwnerResolver(
            app: { apps[$0] }, responsible: { responsible[$0] }, parent: { parents[$0] }, processName: { names[$0] }
        )
    }

    @Test func anAppIsNobodysHelper() {
        let identity = resolver(responsible: [100: 100]).identity(of: 100, bundleID: "com.apple.Safari")
        #expect(identity == ProcessIdentity(name: "Safari", isApp: true, owner: nil))
    }

    @Test func aHelperBelongsToTheAppResponsibleForIt() {
        let identity = resolver(responsible: [205: 100], parents: [205: 1], names: [205: "com.apple.WebKit.GPU"])
            .identity(of: 205, bundleID: "com.apple.WebKit.GPU")
        #expect(identity.owner == ProcessOwner(pid: 100, bundleID: "com.apple.Safari", name: "Safari"))
        #expect(!identity.isApp)
        #expect(identity.name == "com.apple.WebKit.GPU")
    }

    /// Seen on a real Mac (2026-12-16): the helpers that play a browser's
    /// sound are, to the system, small applications of their own. They are
    /// still the browser's.
    @Test func aHelperThatLooksLikeAnAppStillBelongsToItsApp() {
        let helper = ProcessOwnerResolver.App(bundleID: "com.apple.WebKit.GPU", name: "Safari Graphics and Media")
        let identity = resolver(apps: [100: Self.safari, 205: helper], responsible: [205: 100])
            .identity(of: 205, bundleID: "com.apple.WebKit.GPU")
        #expect(identity.owner?.bundleID == "com.apple.Safari")
        #expect(!identity.isApp)
        #expect(identity.name == "com.apple.WebKit.GPU")
    }

    /// The same kind of helper, working for a background service: nobody's
    /// row in a mixer.
    @Test func aHelperOfSomethingThatIsNotAnAppIsNotAnAppEither() {
        let helper = ProcessOwnerResolver.App(bundleID: "com.apple.WebKit.GPU", name: "agent Graphics and Media")
        let identity = resolver(apps: [300: helper], responsible: [300: 50], parents: [300: 1])
            .identity(of: 300, bundleID: "com.apple.WebKit.GPU")
        #expect(identity.owner == nil)
        #expect(!identity.isApp)
    }

    @Test func anAppTheSystemSaysNothingAboutIsStillAnApp() {
        let identity = resolver().identity(of: 100, bundleID: "com.apple.Safari")
        #expect(identity == ProcessIdentity(name: "Safari", isApp: true, owner: nil))
    }

    /// A player started from a terminal window: nothing is "responsible",
    /// but its parent's parent is an app.
    @Test func otherwiseItBelongsToItsNearestAncestorThatIsAnApp() {
        let identity = resolver(parents: [900: 800, 800: 400], names: [900: "afplay"])
            .identity(of: 900, bundleID: "")
        #expect(identity.owner == ProcessOwner(pid: 400, bundleID: "com.apple.Terminal", name: "Terminal"))
        #expect(identity.name == "afplay")
    }

    @Test func aResponsibleProcessThatIsNotAnAppIsPassedOver() {
        let identity = resolver(responsible: [900: 50], parents: [900: 400]).identity(of: 900, bundleID: "x.tool")
        #expect(identity.owner?.pid == 400)
    }

    @Test func aProcessNobodyKnowsHasNoOwnerAndIsNamedByItsBundle() {
        let identity = resolver(parents: [7: 1]).identity(of: 7, bundleID: "com.apple.audio.daemon")
        #expect(identity == ProcessIdentity(name: "com.apple.audio.daemon", isApp: false, owner: nil))
    }

    @Test func aLoopAmongParentsEnds() {
        let identity = resolver(parents: [7: 8, 8: 7]).identity(of: 7, bundleID: "loop")
        #expect(identity.owner == nil)
    }

    @Test func aVeryLongLineOfParentsIsGivenUpOn() {
        var parents: [Int32: Int32] = [:]
        for pid in Int32(1000)..<1100 { parents[pid] = pid + 1 }
        parents[1100] = 400
        #expect(resolver(parents: parents).identity(of: 1000, bundleID: "deep").owner == nil)
    }

    // MARK: The real system (read only)

    @Test func theSystemsFirstProcessHasNoOwner() {
        let identity = ProcessOwnerResolver.system.identity(of: 1, bundleID: "")
        #expect(identity.owner == nil)
        #expect(!identity.isApp)
    }

    @Test func aProcessThatDoesNotExistIsHarmless() {
        let identity = ProcessOwnerResolver.system.identity(of: 2_000_000_000, bundleID: "gone")
        #expect(identity == ProcessIdentity(name: "gone", isApp: false, owner: nil))
    }

    @Test func thisTestProcessCanBeAskedAbout() {
        let identity = ProcessOwnerResolver.system.identity(of: getpid(), bundleID: "")
        #expect(!identity.name.isEmpty)
        #expect(identity.owner?.pid != getpid())
    }
}
