import PrefillBridge
import XCTest

final class SuggestionSessionTests: XCTestCase {
    private let shown = ShownSuggestion(source: "anthropic", route: "chat_reply", bundleID: "com.tinyspeck.slackmacgap", latencyMs: 900, count: 3)

    func testNewFieldCommitsPreviousTextAndSchedulesFetch() {
        var s = SuggestionSession()
        s.handle(.otherKey(hasModifiers: false))
        let effects = s.handle(.focusedNewField)
        XCTAssertEqual(effects, [.cancelPending, .commitFieldText(learn: true, accepted: false), .schedule(after: SuggestionSession.focusDelay)])
        XCTAssertFalse(s.typedInField)
        XCTAssertTrue(s.mayFetch)
    }

    func testTypingBlocksFetchUntilReturnRearms() {
        var s = SuggestionSession()
        XCTAssertEqual(s.handle(.otherKey(hasModifiers: false)), [.cancelPending])
        XCTAssertFalse(s.mayFetch)
        XCTAssertFalse(s.allowsSuggestion(fieldIsEmpty: true, onBlankTrailingLine: false))

        let effects = s.handle(.returnKey)
        XCTAssertEqual(effects, [
            .cancelPending,
            .commitFieldText(learn: true, accepted: false),
            .invalidatePrewarmWindow,
            .schedule(after: SuggestionSession.newLineDelay),
        ])
        XCTAssertTrue(s.newLineArmed)
        XCTAssertTrue(s.mayFetch)
        XCTAssertTrue(s.allowsSuggestion(fieldIsEmpty: false, onBlankTrailingLine: true))
        XCTAssertFalse(s.allowsSuggestion(fieldIsEmpty: false, onBlankTrailingLine: false))
    }

    func testTypingOnArmedLineReschedules() {
        var s = SuggestionSession()
        s.handle(.returnKey)
        XCTAssertEqual(s.handle(.otherKey(hasModifiers: false)), [.cancelPending, .schedule(after: SuggestionSession.newLineDelay)])
        XCTAssertEqual(s.handle(.otherKey(hasModifiers: true)), [.cancelPending])
    }

    func testEscapeDisarmsNewLine() {
        var s = SuggestionSession()
        s.handle(.returnKey)
        s.handle(.escapeKey)
        XCTAssertFalse(s.newLineArmed)
    }

    func testStaleGenerationDropped() {
        var s = SuggestionSession()
        let first = s.beginRequest()
        XCTAssertTrue(s.isCurrent(first))
        s.handle(.otherKey(hasModifiers: true))
        XCTAssertFalse(s.isCurrent(first))
        let second = s.beginRequest()
        XCTAssertTrue(s.isCurrent(second))
        s.handle(.navigation)
        XCTAssertFalse(s.isCurrent(second))
    }

    func testTypedOverVersusDismissedTelemetry() {
        var typed = SuggestionSession()
        typed.handle(.presented(shown))
        XCTAssertEqual(typed.handle(.overlayKey(.passThrough)), [.record(.typedOver, shown, acceptedIndex: nil)])
        XCTAssertNil(typed.shown)

        var dismissed = SuggestionSession()
        dismissed.handle(.presented(shown))
        XCTAssertEqual(dismissed.handle(.overlayKey(.dismiss)), [.record(.dismissed, shown, acceptedIndex: nil), .cancelPending])

        var clicked = SuggestionSession()
        clicked.handle(.presented(shown))
        XCTAssertEqual(clicked.handle(.outsideClick(overlayVisible: false)), [.cancelPending])
    }

    func testDismissRecordsOnlyOnce() {
        var s = SuggestionSession()
        s.handle(.presented(shown))
        s.handle(.overlayKey(.passThrough))
        XCTAssertEqual(s.handle(.overlayKey(.dismiss)), [.cancelPending])
    }

    func testAcceptRecordsAndBlocksRefetch() {
        var s = SuggestionSession()
        s.handle(.returnKey)
        s.handle(.presented(shown))
        let effects = s.handle(.accepted(index: 1, inserted: true))
        XCTAssertEqual(effects, [.cancelPending, .invalidatePrewarmWindow, .record(.accepted, shown, acceptedIndex: 1)])
        XCTAssertTrue(s.acceptedInField)
        XCTAssertFalse(s.newLineArmed)
        XCTAssertFalse(s.mayFetch)
        XCTAssertEqual(s.handle(.leftField), [.cancelPending, .commitFieldText(learn: true, accepted: true)])
    }

    func testAcceptWithNothingToInsertOnlyCancels() {
        var s = SuggestionSession()
        s.handle(.presented(shown))
        XCTAssertEqual(s.handle(.accepted(index: 0, inserted: false)), [.cancelPending])
        XCTAssertFalse(s.acceptedInField)
    }

    func testPausedAppKeepsSameFieldButCommitsOnFieldChange() {
        var s = SuggestionSession()
        s.handle(.returnKey)
        XCTAssertEqual(s.handle(.appPaused(sameField: true)), [.cancelPending])
        XCTAssertTrue(s.newLineArmed)
        XCTAssertEqual(s.handle(.appPaused(sameField: false)), [.cancelPending, .commitFieldText(learn: false, accepted: false)])
        XCTAssertFalse(s.newLineArmed)
    }

    func testLeavingFieldClearsArmedLine() {
        var s = SuggestionSession()
        s.handle(.returnKey)
        s.handle(.leftField)
        XCTAssertFalse(s.newLineArmed)
        XCTAssertTrue(s.mayFetch)
    }

    func testImagePasteResetsTypingFlags() {
        var s = SuggestionSession()
        s.handle(.otherKey(hasModifiers: false))
        s.handle(.imagePasteFocused)
        XCTAssertTrue(s.allowsSuggestion(fieldIsEmpty: true, onBlankTrailingLine: false))
    }

    func testRefocusedEmptyFieldReschedulesAfterOutsideClickUnlessTyped() {
        var s = SuggestionSession()
        s.handle(.presented(shown))
        _ = s.handle(.outsideClick(overlayVisible: true))
        XCTAssertEqual(s.handle(.refocusedEmptyField), [.cancelPending, .schedule(after: SuggestionSession.focusDelay)])

        // Once the user typed in the field, clicking inside it does not re-trigger suggestions.
        s.handle(.otherKey(hasModifiers: false))
        XCTAssertEqual(s.handle(.refocusedEmptyField), [])
    }
}
