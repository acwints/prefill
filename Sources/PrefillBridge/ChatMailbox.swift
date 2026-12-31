import Foundation

public struct ChatMailbox: Equatable, Sendable {
    public private(set) var messages: [ChatMessage]
    public init(messages: [ChatMessage] = []) { self.messages = messages }
    public var unreadCount: Int { messages.filter { $0.role == "assistant" && $0.readAt == nil && $0.archivedAt == nil }.count }
    public var inbox: [ChatMessage] { messages.filter { $0.archivedAt == nil } }
    public var archived: [ChatMessage] { messages.filter { $0.archivedAt != nil } }
    public mutating func append(_ message: ChatMessage) { messages.append(message) }
    public mutating func markRead(_ id: UUID, read: Bool = true) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].readAt = read ? Date() : nil
    }
    public mutating func markAllRead() {
        for index in messages.indices where messages[index].archivedAt == nil { messages[index].readAt = Date() }
    }
    public mutating func archive(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].archivedAt = Date()
        messages[index].readAt = Date()
    }
    public mutating func restore(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].archivedAt = nil
    }
    public mutating func archiveAll() {
        for id in messages.filter({ $0.archivedAt == nil }).map(\.id) { archive(id) }
    }
    @discardableResult public mutating func remove(_ id: UUID) -> ChatMessage? {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return nil }
        return messages.remove(at: index)
    }
    public mutating func undoRemoval(_ message: ChatMessage) {
        guard !messages.contains(where: { $0.id == message.id }) else { return }
        messages.append(message)
        messages.sort { $0.date < $1.date }
    }
}
