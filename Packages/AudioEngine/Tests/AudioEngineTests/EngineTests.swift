import AudioEngine
import Testing

@Suite struct EngineTests {
    @Test func linksAgainstRealtimeCore() {
        #expect(Engine().coreABIVersion == 2)
    }
}
