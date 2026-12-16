@testable import AudioEngine
import Testing

@Suite struct IdentityCacheTests {
    private let unknown = ProcessIdentity(name: "helper", isApp: false, owner: nil)
    private let known = ProcessIdentity(
        name: "helper", isApp: false, owner: ProcessOwner(pid: 1, bundleID: "browser", name: "Browser")
    )

    @Test func aKnownAnswerIsKeptAtOnce() {
        var cache = IdentityCache()
        cache.learn(known, about: 10)
        #expect(cache.settled(10) == known)
    }

    /// Asked too early, the system does not know yet whose helper it is.
    @Test func anUnknownOneIsAskedAboutAFewMoreTimes() {
        var cache = IdentityCache()
        for _ in 1..<IdentityCache.asksBeforeUnknownIsBelieved {
            cache.learn(unknown, about: 10)
            #expect(cache.settled(10) == nil)
        }
        cache.learn(unknown, about: 10)
        #expect(cache.settled(10) == unknown)
    }

    @Test func anAnswerThatComesLateIsTaken() {
        var cache = IdentityCache()
        cache.learn(unknown, about: 10)
        cache.learn(known, about: 10)
        #expect(cache.settled(10) == known)
    }

    @Test func aProcessThatIsGoneIsForgotten() {
        var cache = IdentityCache()
        cache.learn(known, about: 10)
        cache.keep(only: [11])
        #expect(cache.settled(10) == nil)
    }
}
