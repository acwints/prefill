import Foundation
import PrefillBridge
import XCTest

final class ChatMailboxTests: XCTestCase {
    func testOldHistoryLoadsIntoUnreadInbox() throws {
        let old = Data(#"[{"id":"00000000-0000-0000-0000-000000000001","role":"assistant","text":"An idea","date":0}]"#.utf8)
        let messages = try JSONDecoder().decode([ChatMessage].self, from: old)
        let box = ChatMailbox(messages: messages)
        XCTAssertEqual(box.unreadCount, 1)
        XCTAssertEqual(box.inbox, messages)
    }
    func testArchiveAllPreservesHistory() throws {
        let a = ChatMessage(role: "assistant", text: "First")
        let b = ChatMessage(role: "assistant", text: "Second")
        var box = ChatMailbox(messages: [a, b])
        box.markRead(a.id)
        XCTAssertEqual(box.unreadCount, 1)
        box.archiveAll()
        XCTAssertEqual(box.messages.count, 2)
        XCTAssertEqual(box.unreadCount, 0)
        XCTAssertTrue(box.inbox.isEmpty)
        XCTAssertTrue(box.messages.allSatisfy { $0.archivedAt != nil })
        let loaded = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(box.messages))
        box = ChatMailbox(messages: loaded)
        XCTAssertTrue(box.inbox.isEmpty)
        let fresh = ChatMessage(role: "assistant", text: "Fresh comment")
        box.append(fresh)
        XCTAssertEqual(box.inbox.map(\.id), [fresh.id])
        box.markRead(fresh.id)
        XCTAssertEqual(box.unreadCount, 0)
        box.markRead(fresh.id, read: false)
        XCTAssertEqual(box.unreadCount, 1)
    }
    func testArchivedMessageCanMoveBackToTheInbox() {
        let a = ChatMessage(role: "assistant", text: "First")
        let b = ChatMessage(role: "assistant", text: "Second")
        var box = ChatMailbox(messages: [a, b])
        box.archiveAll()
        XCTAssertEqual(box.archived.map(\.id), [a.id, b.id])
        box.restore(a.id)
        XCTAssertEqual(box.inbox.map(\.id), [a.id])
        XCTAssertEqual(box.archived.map(\.id), [b.id])
        XCTAssertEqual(box.unreadCount, 0)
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
        XCTAssertEqual(box.messages.first { $0.archivedAt != nil }?.id, a.id)
        XCTAssertEqual(box.unreadCount, 1)
        box.markAllRead()
        XCTAssertEqual(box.unreadCount, 0)
        XCTAssertNil(box.remove(UUID()))
    }
}
