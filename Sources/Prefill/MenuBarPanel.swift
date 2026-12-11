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
    @State private var hoverPause = false
    @State private var hoverDuration = false

    var body: some View {
        HStack(spacing: 8) {
            if pause.isPaused {
                HStack(spacing: 6) {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.orange)
                    Text(PauseModel.label(pause.until))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Button {
                    pause.onResume?()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .semibold))
                        Text("Resume")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Toggle(isOn: Binding(get: { proactive }, set: { chat.proactive = $0 })) {
                    Text("Proactive chat")
                        .foregroundStyle(proactive ? .primary : .secondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Allow proactive check-in messages in Chat")

                Spacer(minLength: 8)

                HStack(spacing: 0) {
                    Button {
                        pause.onPause?(.indefinite)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Pause")
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(hoverPause ? Color.primary.opacity(0.08) : .clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hoverPause = $0 }
                    .help("Pause Prefill until resumed")

                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 1, height: 14)

                    Menu {
                        ForEach(PauseOption.allCases, id: \.self) { option in
                            Button(option.title) { pause.onPause?(option) }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .frame(width: 24, height: 26)
                            .background(hoverDuration ? Color.primary.opacity(0.08) : .clear)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .onHover { hoverDuration = $0 }
                    .help("Pause for a set duration")
                    .accessibilityLabel("Pause duration")
                }
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .font(.system(size: 12))
        .onReceive(chat.$proactive.removeDuplicates()) { proactive = $0 }
    }
}
