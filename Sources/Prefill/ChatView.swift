import AppKit
import PrefillBridge
import SwiftUI

struct ChatView: View {
    @ObservedObject var chat: Chat
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AgentAvatar(size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Prefill").font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 4) {
                        Circle().fill(chat.proactive ? Color.green : Color.secondary).frame(width: 5, height: 5)
                        Text(chat.proactive ? "Watching" : "Paused").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button { chat.proactive.toggle() } label: {
                    Image(systemName: chat.proactive ? "pause.fill" : "play.fill").frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .help(chat.proactive ? "Pause live chat" : "Resume live chat")
                .accessibilityLabel(chat.proactive ? "Pause live chat" : "Resume live chat")
                Menu {
                    Button("Mark all as read") { chat.markAllRead() }.disabled(chat.unreadCount == 0)
                    Button("Archive all") { chat.archiveAll() }.disabled(chat.visibleMessages.isEmpty)
                } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Chat actions").accessibilityLabel("Chat actions")
            }.padding(.horizontal, 16).padding(.vertical, 12)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    if chat.visibleMessages.isEmpty {
                        Text("No messages yet").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 48)
                    }
                    ForEach(chat.visibleMessages.reversed()) { message in
                        messageRow(message)
                        Divider().padding(.leading, 54)
                    }
                }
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
        return HStack(alignment: .top, spacing: 10) {
            if message.role == "assistant" {
                AgentAvatar(size: 26)
            } else {
                Image(systemName: "person.crop.circle.fill").font(.system(size: 26)).foregroundStyle(.secondary)
                    .frame(width: 26, height: 26).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(message.role == "assistant" ? "Prefill" : "You")
                        .font(.system(size: 12, weight: .semibold))
                    if unread { Circle().fill(Color.accentColor).frame(width: 6, height: 6).accessibilityLabel("Unread") }
                    Spacer(minLength: 4)
                    Text(message.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Button {
                        if message.archivedAt == nil { chat.archive(message.id) } else { chat.restore(message.id) }
                    } label: {
                        Image(systemName: message.archivedAt == nil ? "archivebox" : "tray.and.arrow.up")
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .help(message.archivedAt == nil ? "Archive message" : "Move to Inbox")
                    .accessibilityLabel(message.archivedAt == nil ? "Archive message" : "Move to Inbox")
                    Menu {
                        messageActions(message, unread: unread)
                    } label: { Image(systemName: "ellipsis").frame(width: 20, height: 22) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Message actions")
                }
                Text(message.text).font(.system(size: 13)).lineSpacing(3)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(unread ? Color.accentColor.opacity(0.045) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { if unread { chat.markRead(message.id) } }
        .contextMenu { messageActions(message, unread: unread) }
    }

    @ViewBuilder private func messageActions(_ message: ChatMessage, unread: Bool) -> some View {
        if message.archivedAt == nil {
            Button(unread ? "Mark as read" : "Mark as unread") { chat.markRead(message.id, read: unread) }
            Button("Archive") { chat.archive(message.id) }
        } else {
            Button("Move to Inbox") { chat.restore(message.id) }
        }
        Divider()
        Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(message.text, forType: .string) }
        Button("Delete", role: .destructive) { chat.delete(message.id) }
    }
}
