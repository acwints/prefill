import PrefillBridge
import AppKit
import SwiftUI

struct MenuBarPanel: View {
    @ObservedObject var chat: Chat
    @ObservedObject var pause: PauseModel
    @State private var excludedApps = SettingsStore.shared.current.excludedApps
    let appControl: AppFieldControl
    let onApply: (Config) -> Void
    let onPermissions: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Picker("Prefill", selection: $chat.tab) {
                Text(chat.unread ? "Chat •" : "Chat").tag(0)
                Text("Apps").tag(1)
                Text("Settings").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 8)

            ZStack {
                if chat.tab == 0 {
                    ChatView(chat: chat)
                }
                if chat.tab == 1 {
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
                    .opacity(chat.tab == 2 ? 1 : 0)
                    .allowsHitTesting(chat.tab == 2)
                    .disabled(chat.tab != 2)
                    .accessibilityHidden(chat.tab != 2)
            }
            .frame(height: 440)

            Divider()
            PauseBar(pause: pause)
                .padding(.horizontal, 16)
                .frame(height: 38)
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

    var body: some View {
        HStack {
            if pause.isPaused {
                Text(PauseModel.label(pause.until))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Resume") { pause.onResume?() }
            } else {
                Spacer()
                Menu("Pause Prefill") {
                    ForEach(PauseOption.allCases, id: \.self) { option in
                        Button(option.title) { pause.onPause?(option) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .font(.system(size: 12))
    }
}
