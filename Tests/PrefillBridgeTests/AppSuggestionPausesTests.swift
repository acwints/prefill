import Foundation
import PrefillBridge
import XCTest

final class AppSuggestionPausesTests: XCTestCase {
    func testPauseIsPerAppExpiresAndSurvivesRestart() throws {
        let now = Date(timeIntervalSince1970: 1000)
        var pauses = AppSuggestionPauses()
        pauses.pause("app.code", until: now.addingTimeInterval(3600))
        XCTAssertTrue(pauses.isPaused("app.code", now: now))
        XCTAssertFalse(pauses.isPaused("app.notes", now: now))
        let restored = try JSONDecoder().decode(AppSuggestionPauses.self, from: JSONEncoder().encode(pauses))
        XCTAssertTrue(restored.isPaused("app.code", now: now.addingTimeInterval(3599)))
        XCTAssertFalse(restored.isPaused("app.code", now: now.addingTimeInterval(3600)))
        pauses.pause("app.notes", until: .distantFuture)
        pauses.resume("app.code")
        XCTAssertFalse(pauses.isPaused("app.code", now: now))
        XCTAssertTrue(pauses.isPaused("app.notes", now: now))
    }
}
