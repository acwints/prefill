import AutocompleteCore
import PrefillBridge
import XCTest

final class SuggestionFreshnessTests: XCTestCase {
    func testNavigationAndTypingRejectPendingSuggestions() {
        let original = TextFieldContext(beforeCursor: "", target: AppTarget(bundleIdentifier: "app.one", appName: "One", windowTitle: "Page A"), placeholder: "Message")
        XCTAssertTrue(PrefillCompatibility.isCurrentSuggestion(expected: original, current: original))
        var changed = original
        changed.target = AppTarget(bundleIdentifier: "app.two", appName: "Two", windowTitle: "Page A")
        XCTAssertFalse(PrefillCompatibility.isCurrentSuggestion(expected: original, current: changed))
        changed = original
        changed.target = AppTarget(bundleIdentifier: "app.one", appName: "One", windowTitle: "Page B")
        XCTAssertFalse(PrefillCompatibility.isCurrentSuggestion(expected: original, current: changed))
        changed = original
        changed.beforeCursor = "Already typing"
        XCTAssertFalse(PrefillCompatibility.isCurrentSuggestion(expected: original, current: changed))
        changed = original
        changed.placeholder = "Different field"
        XCTAssertFalse(PrefillCompatibility.isCurrentSuggestion(expected: original, current: changed))
    }
}
