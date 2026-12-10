import PrefillBridge
import AppKit
import SwiftUI

struct MenuBarPanel: View {
    let chat: Chat
    let pause: PauseModel
    @State private var tab = 0
    @State private var unread = false
    @State private var excludedApps = SettingsStore.shared.current.excludedApps
    let appControl: AppFieldControl
    let onApply: (Config) -> Void
    let onPermissions: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Picker("Prefill", selection: $tab) {
                Text(unread ? "Chat •" : "Chat").tag(0)
                Text("Apps").tag(1)
                Text("Settings").tag(2)
            }
            .onReceive(chat.unreadChanges) { unread = $0 }
            .onChange(of: tab) { _, value in chat.tab = value }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 8)

            ZStack {
                if tab == 0 {
                    ChatView(chat: chat)
                }
                if tab == 1 {
                    ScrollView {
                        AppSuggestionSettings(control: appControl, excludedApps: excludedApps) { appID in
                            var config = SettingsStore.shared.current
                            config.excludedApps.removeAll { $0 == appID }
                            SettingsStore.shared.save(config)
                            excludedApps = config.excludedApps
                            onApply(config)
                        }
                        .padding(16)
                    }
                    .onAppear { excludedApps = SettingsStore.shared.current.excludedApps }
                }
                SettingsRootView(onApply: onApply, onPermissions: onPermissions)
                    .opacity(tab == 2 ? 1 : 0)
                    .allowsHitTesting(tab == 2)
                    .disabled(chat.tab != 2)
                    .accessibilityHidden(chat.tab != 2)
            }
            .frame(height: 440)

            Divider()
            PauseBar(pause: pause, chat: chat)
                .padding(.horizontal, 16)
                .frame(height: 40)
        }
        .frame(width: 380)
    }
}

enum PauseOption: String, CaseIterable {
    case hour, tomorrow, indefinite

    var title: String {
        switch self {
        case .hour: "For 1 Hour"
        case .tomorrow: "Until Tomorrow"
        case .indefinite: "Until I Resume"
        }
    }

    /// nil means until resumed. "Tomorrow" is 8:00 the next morning.
    func endDate(now: Date = Date()) -> Date? {
        switch self {
        case .hour: return now.addingTimeInterval(3600)
        case .tomorrow:
            let cal = Calendar.current
            let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now
            return cal.date(bySettingHour: 8, minute: 0, second: 0, of: next)
        case .indefinite: return nil
        }
    }
}

@MainActor
final class PauseModel: ObservableObject {
    @Published var until: Date?
    var onPause: ((PauseOption) -> Void)?
    var onResume: (() -> Void)?

    var isPaused: Bool { until != nil }

    static func label(_ until: Date?) -> String {
        guard let until else { return "" }
        if until == .distantFuture { return "Paused" }
        let f = DateFormatter()
        f.dateStyle = Calendar.current.isDateInToday(until) ? .none : .short
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return "Paused until \(f.string(from: until))"
    }
}

private struct PauseBar: View {
    @ObservedObject var pause: PauseModel
    let chat: Chat
    @State private var proactive = true

    var body: some View {
        HStack {
            if pause.isPaused {
                Text(PauseModel.label(pause.until))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                if pause.isPaused {
                    Button("Resume Prefill") { pause.onResume?() }
                } else {
                    Menu("Pause Prefill") {
                        ForEach(PauseOption.allCases, id: \.self) { option in
                            Button(option.title) { pause.onPause?(option) }
                        }
                    }
                }
                Divider()
                Button(proactive ? "Pause proactive messages" : "Resume proactive messages") {
                    chat.proactive.toggle()
                }
            } label: {
                Label("Pause controls", systemImage: pause.isPaused ? "pause.circle.fill" : "pause.circle")
                    .padding(.trailing, 12)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .font(.system(size: 12))
        .onReceive(chat.$proactive.removeDuplicates()) { proactive = $0 }
    }
}
