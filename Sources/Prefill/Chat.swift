import AppKit
import Combine
import PrefillBridge
import SwiftUI

@MainActor
final class Chat: ObservableObject {
    @Published private var mailbox = ChatMailbox()
    @Published private(set) var deletedMessage: ChatMessage?
    var messages: [ChatMessage] { mailbox.messages }
    var visibleMessages: [ChatMessage] { mailbox.messages(in: .inbox) }
    var unreadCount: Int { mailbox.unreadCount }
    var unread: Bool { unreadCount > 0 }
    var unreadChanges: AnyPublisher<Bool, Never> {
        $mailbox.map { $0.unreadCount > 0 }.removeDuplicates().eraseToAnyPublisher()
    }
    var tab = 0 { didSet { if panelOpen { visible = tab == 0 } } }
    var panelOpen = false { didSet { visible = panelOpen && tab == 0 } }
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published var proactive = !UserDefaults.standard.bool(forKey: "chat.viewerPaused") {
        didSet {
            UserDefaults.standard.set(!proactive, forKey: "chat.viewerPaused")
            if proactive { checkIn() }
            if !proactive && backgroundRequest { stop() }
        }
    }
    var onUnread: (() -> Void)?
    /// True while Prefill is paused: no proactive check-ins.
    var suspended = false { didSet { if suspended && backgroundRequest { stop() } } }
    var visible = false
    private let stream: StreamWatcher
    private var task: Task<Void, Never>?
    private var timer: Timer?
    private var requestID = UUID()
    private var backgroundRequest = false
    private var lastCheck = Date.distantPast
    private var lastAttempt = Date.distantPast
    private var lastMessage = Date.distantPast
    private let file = Paths.dir.appendingPathComponent("chat/history.json")

    init(stream: StreamWatcher) {
        self.stream = stream
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([ChatMessage].self, from: data) {
            mailbox = ChatMailbox(messages: saved)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIn() }
        }
    }

    func stop() {
        requestID = UUID()
        task?.cancel()
        task = nil
        busy = false
        backgroundRequest = false
    }

    func markRead(_ id: UUID, read: Bool = true) { mailbox.markRead(id, read: read); saveMailbox() }
    func markAllRead() { mailbox.markAllRead(); saveMailbox() }
    func archive(_ id: UUID) { mailbox.archive(id); saveMailbox() }
    func archiveAll() { mailbox.archiveAll(); saveMailbox() }
    func restore(_ id: UUID) { mailbox.restore(id); saveMailbox() }
    func delete(_ id: UUID) { deletedMessage = mailbox.remove(id); saveMailbox() }
    func undoDelete() {
        guard let message = deletedMessage else { return }
        mailbox.undoRemoval(message)
        deletedMessage = nil
        saveMailbox()
    }
    private func saveMailbox() { persist(); onUnread?() }

    private func persist() {
        do {
            try JSONEncoder().encode(messages).write(to: file, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { self.error = "Could not save chat history: \(error.localizedDescription)" }
    }

    private func checkIn() {
        guard proactive, !suspended, !busy, stream.onAir, Date().timeIntervalSince(lastAttempt) >= 60,
              Date().timeIntervalSince(lastMessage) >= 180,
              let newest = stream.buffer.snapshot().last, newest.ts > lastCheck,
              Date().timeIntervalSince(newest.ts) < 180 else { return }
        lastCheck = newest.ts
        lastAttempt = Date()
        request(proactive: true)
    }

    private func request(proactive background: Bool) {
        let config = SettingsStore.shared.current
        let context = stream.recentContext(maxChars: 10000)
        let history = messages
        error = nil
        busy = true
        backgroundRequest = background
        let id = UUID()
        requestID = id
        task = Task { [weak self] in
            do {
                let brainModelOverride = config.writerProvider.lowercased() == "openai" ? config.openaiBrainModel : nil
                let endpoint = try ProviderResolver.resolve(config, modelOverride: brainModelOverride).mapError { ChatError.message($0.description) }.get()
                let body = ChatCodec.body(model: endpoint.model, anthropic: endpoint.isAnthropic, history: history, context: context, proactive: background)
                let (data, status) = try await LLMClient().send(endpoint: endpoint, body: body, timeout: 60)
                let answer = try ChatCodec.parse(data, anthropic: endpoint.isAnthropic, status: status)
                guard let self, self.requestID == id, !Task.isCancelled else { return }
                if !background || (self.proactive && self.stream.onAir && answer != "[SILENT]") {
                    if !background || !self.messages.suffix(8).contains(where: { $0.role == "assistant" && $0.text == answer }) {
                        self.mailbox.append(ChatMessage(role: "assistant", text: answer))
                        self.lastMessage = Date()
                        self.persist()
                        self.onUnread?()
                    }
                }
                self.busy = false
                self.backgroundRequest = false
            } catch {
                guard let self, self.requestID == id, !Task.isCancelled else { return }
                self.error = error.localizedDescription
                self.busy = false
                self.backgroundRequest = false
            }
        }
    }
}
