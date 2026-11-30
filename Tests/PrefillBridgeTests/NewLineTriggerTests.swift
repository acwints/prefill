import PrefillBridge
import XCTest

final class NewLineTriggerTests: XCTestCase {
    func testSpaceAcceptsOnBlankTrailingLine() {
        for before in ["Hello\n", "Hello\n  ", "Hello\nStarted", "Hello"] {
            let blank = NewLineTrigger.isEligible(before: before, after: "", isSingleLine: false)
            XCTAssertEqual(KeybindingPolicy.resolve(
                keyCode: KeybindingPolicy.keySpace, shift: false, hasModifiers: false,
                mode: .smart, fieldIsEmpty: false, atEndOfLine: true,
                onBlankTrailingLine: blank
            ), blank ? .accept : .passThrough)
        }
    }

    func testOnlyBlankTrailingLineIsEligible() {
        XCTAssertTrue(NewLineTrigger.isEligible(before: "Hello\n", after: "", isSingleLine: false))
        XCTAssertTrue(NewLineTrigger.isEligible(before: "Hello\r\n  ", after: "", isSingleLine: false))
        for before in ["", "Hello", "Hello\nStarted"] {
            XCTAssertFalse(NewLineTrigger.isEligible(before: before, after: "", isSingleLine: false))
        }
        XCTAssertFalse(NewLineTrigger.isEligible(before: "Hello\n", after: "existing", isSingleLine: false))
        XCTAssertFalse(NewLineTrigger.isEligible(before: "Hello\n", after: "", isSingleLine: true))
    }
}
