@testable import MenuBarApp
import Testing

@Suite struct ProfileNamesTests {
    @Test func theFirstSuggestionIsProfileOne() {
        #expect(ProfileNames.suggestion(existing: []) == "Profile 1")
    }

    @Test func aSuggestionIsNeverANameInUse() {
        #expect(ProfileNames.suggestion(existing: ["Profile 1", "Evening", "Profile 2"]) == "Profile 3")
        #expect(ProfileNames.suggestion(existing: ["Profile 2"]) == "Profile 1")
    }
}
