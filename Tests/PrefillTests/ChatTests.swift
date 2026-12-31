import PrefillBridge
import XCTest
@testable import Prefill

@MainActor
final class ChatTests: XCTestCase {
    func testRestoredMessageIsBackInTheInboxAfterRelaunch() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ChatTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("history.json")
        let messages = ["First", "Second"].map { ChatMessage(role: "assistant", text: $0) }
        try JSONEncoder().encode(messages).write(to: file)

        let chat = Chat(stream: StreamWatcher(), file: file)
        chat.archiveAll()
        XCTAssertEqual(Chat(stream: StreamWatcher(), file: file).archived.map(\.text), ["First", "Second"])
        chat.restore(messages[0].id)
        let relaunched = Chat(stream: StreamWatcher(), file: file)
        XCTAssertEqual(relaunched.inbox.map(\.text), ["First"])
        XCTAssertEqual(relaunched.archived.map(\.text), ["Second"])
    }
}
