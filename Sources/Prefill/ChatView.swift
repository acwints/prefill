import AppKit
import PrefillBridge
import SwiftUI

struct ChatView: View {
    @ObservedObject var chat: Chat
    @State private var showsArchive = false
    private var shown: [ChatMessage] { showsArchive ? chat.archived : chat.inbox }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(showsArchive ? "Archive" : "Inbox").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    if showsArchive {
                        Button("Show Inbox") { showsArchive = false }
                    } else {
                        Button("Mark All as Read") { chat.markAllRead() }.disabled(chat.unreadCount == 0)
                        Button("Archive All") { chat.archiveAll() }.disabled(chat.inbox.isEmpty)
                        Button("Show Archive") { showsArchive = true }.disabled(chat.archived.isEmpty)
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 40, height: 40) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Inbox Actions").accessibilityLabel("Inbox Actions")
            }.padding(.leading, 16).padding(.trailing, 8)

            ScrollView {
                LazyVStack(spacing: 4) {
                    if shown.isEmpty {
                        Text("No messages yet").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 48)
                    }
                    ForEach(shown.reversed()) { message in
                        messageRow(message)
                    }
                }.padding(.horizontal, 8)
            }
            if chat.deletedMessage != nil {
                HStack {
                    Text("Message deleted").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") { chat.undoDelete() }.font(.caption)
                }.padding(.horizontal, 16).padding(.vertical, 8)
            }
            if let error = chat.error {
                Divider()
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }
    }

    private func messageRow(_ message: ChatMessage) -> some View {
        let unread = message.readAt == nil && message.archivedAt == nil && message.role == "assistant"
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if unread {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                        .accessibilityLabel("Unread")
                }
                Text(message.role == "assistant" ? "Prefill" : "You")
                    .fontWeight(unread ? .semibold : .regular)
                Text(message.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Menu {
                    messageActions(message, unread: unread)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 40, height: 40)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Message actions")
            }
            .font(.caption)
            Text(message.text).font(.callout).lineSpacing(3)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.bottom, 12)
        .background(
            unread ? Color.accentColor.opacity(0.08) : .clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
        .onTapGesture { if unread { chat.markRead(message.id) } }
        .contextMenu { messageActions(message, unread: unread) }
    }

    @ViewBuilder private func messageActions(_ message: ChatMessage, unread: Bool) -> some View {
        if message.archivedAt == nil {
            Button(unread ? "Mark as Read" : "Mark as Unread") { chat.markRead(message.id, read: unread) }
            Button("Archive") { chat.archive(message.id) }
        } else {
            Button("Move to Inbox") { chat.restore(message.id) }
        }
        Divider()
        Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(message.text, forType: .string) }
        Button("Delete", role: .destructive) { chat.delete(message.id) }
    }
}
