import XCTest
@testable import Prefill

final class ProfileTests: XCTestCase {
    func testContactsFillOnlyAMissingOrBlankProfile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileTests-\(UUID().uuidString).md")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        func saved() throws -> String { try String(contentsOf: file, encoding: .utf8) }

        Profile.fill(file, with: Profile.blank)
        XCTAssertEqual(try saved(), Profile.blank)
        Profile.fill(file, with: "First name: Sam\n")
        XCTAssertEqual(try saved(), "First name: Sam\n")

        let typed = Profile.blank.replacingOccurrences(of: "Email:", with: "Email: sam@example.com")
        try typed.write(to: file, atomically: true, encoding: .utf8)
        Profile.fill(file, with: "First name: Sam\n")
        XCTAssertEqual(try saved(), typed)

        try "".write(to: file, atomically: true, encoding: .utf8)
        Profile.fill(file, with: "First name: Sam\n")
        XCTAssertEqual(try saved(), "")
    }
}
