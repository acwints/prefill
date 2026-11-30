import Foundation
import PrefillBridge
import XCTest

final class ChatMailboxTests: XCTestCase {
    func testOldHistoryLoadsIntoUnreadInbox() throws {
        let old = Data(#"[{"id":"00000000-0000-0000-0000-000000000001","role":"assistant","text":"An idea","date":0}]"#.utf8)
        let messages = try JSONDecoder().decode([ChatMessage].self, from: old)
        let box = ChatMailbox(messages: messages)
        XCTAssertEqual(box.unreadCount, 1)
        XCTAssertEqual(box.messages(in: .inbox), messages)
        XCTAssertTrue(box.messages(in: .archive).isEmpty)
    }
    func testArchiveAllPreservesHistoryAndRestoresReadMessages() throws {
        let a = ChatMessage(role: "assistant", text: "First")
        let b = ChatMessage(role: "assistant", text: "Second")
        var box = ChatMailbox(messages: [a, b])
        box.markRead(a.id)
        XCTAssertEqual(box.messages(in: .unread).map(\.id), [b.id])
        box.archiveAll()
        XCTAssertEqual(box.messages.count, 2)
        XCTAssertEqual(box.unreadCount, 0)
        XCTAssertTrue(box.messages(in: .inbox).isEmpty)
        XCTAssertEqual(box.messages(in: .archive).count, 2)
        let loaded = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(box.messages))
        box = ChatMailbox(messages: loaded)
        box.restore(a.id)
        XCTAssertEqual(box.messages(in: .inbox).map(\.id), [a.id])
        XCTAssertEqual(box.unreadCount, 0)
        box.markRead(a.id, read: false)
        XCTAssertEqual(box.unreadCount, 1)
        box.append(ChatMessage(role: "assistant", text: "Fresh comment"))
        XCTAssertEqual(box.messages(in: .inbox).count, 2)
        XCTAssertEqual(box.messages(in: .archive).count, 1)
    }
    func testDeleteUndoPreservesIdentityAndArchiveState() throws {
        let a = ChatMessage(role: "assistant", text: "First")
        var box = ChatMailbox(messages: [a])
        box.archive(a.id)
        let removed = try XCTUnwrap(box.remove(a.id))
        box.append(ChatMessage(role: "assistant", text: "Arrived during undo"))
        box.undoRemoval(removed)
        box.undoRemoval(removed)
        XCTAssertEqual(box.messages.count, 2)
        XCTAssertEqual(box.messages(in: .archive).first?.id, a.id)
        XCTAssertEqual(box.unreadCount, 1)
        box.markAllRead()
        XCTAssertEqual(box.unreadCount, 0)
        XCTAssertNil(box.remove(UUID()))
    }
}
