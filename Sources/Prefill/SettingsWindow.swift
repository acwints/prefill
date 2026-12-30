import AVFoundation
import AppKit
import ApplicationServices
import Combine
import Contacts
import CoreGraphics
import PrefillBridge
import ServiceManagement
import SwiftUI

// MARK: - Native Settings Window

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let onConfigChanged: (Config) -> Void

    init(onConfigChanged: @escaping (Config) -> Void) {
        self.onConfigChanged = onConfigChanged
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SettingsRootView(onApply: onConfigChanged)
        let hosting = NSHostingView(rootView: view)
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        w.title = "Prefill Settings"
        w.contentView = hosting
        w.center()
        w.isReleasedWhenClosed = false
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct SettingsRootView: View {
    @State private var config: Config = SettingsStore.shared.current
    @State private var stored: Config = SettingsStore.shared.current
    @State private var savedBanner = false
    @State private var telemetry = TelemetrySummary.compute(from: TelemetryStore.recent())
    let onApply: (Config) -> Void
    var onPermissions: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    generalTab
                    Divider()
                    DisclosureGroup("Providers & keys") { providersTab.padding(.top, 12) }
                    Divider()
                    DisclosureGroup("Stream & privacy") { streamTab.padding(.top, 12) }
                    Divider()
                    DisclosureGroup("Metrics") { telemetryTab.padding(.top, 12) }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            saveFooter.padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: SettingsStore.didChange)) { _ in
            // Takes over switches changed from the menu so Save does not undo them. Other unsaved edits stay.
            let latest = SettingsStore.shared.current
            if latest.learn != stored.learn { config.learn = latest.learn }
            if latest.studioMic != stored.studioMic { config.studioMic = latest.studioMic }
            if latest.liveStream != stored.liveStream { config.liveStream = latest.liveStream }
            stored = latest
        }
        .onAppear {
            config = SettingsStore.shared.current
            stored = config
            telemetry = TelemetrySummary.compute(from: TelemetryStore.recent())
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingPicker("Presentation", selection: $config.presentationMode,
                          options: PresentationMode.allCases.map { ($0, $0.displayName) })
            settingPicker("Accept with", selection: $config.acceptMode,
                          options: [(.smart, "Space or Enter"), (.tabAccept, "Tab or Enter"), (.spaceAlways, "Space always or Enter")])
            Stepper("Suggestions: \(config.count)", value: $config.count, in: 1...5)
            Toggle("Learn from typing", isOn: $config.learn)
            Toggle("Preload suggestions", isOn: $config.prewarm)

            Divider()

            HStack {
                Button("Edit profile") { NSWorkspace.shared.open(Brain.me) }
                Button("Brain folder") { NSWorkspace.shared.open(Brain.dir) }
                Button("Update brain") {
                    DispatchQueue.global(qos: .utility).async { Brain.consolidateIfDue(force: true) }
                }
            }


        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var providersTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Section("Forms & URLs") {
                Toggle("Use TypeSafe Jev / local System One", isOn: $config.useJev)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Local Jev URL (optional, e.g. http://localhost:8081)").font(.caption).foregroundStyle(.secondary)
                    TextField("http://localhost:8081", text: Binding(
                        get: { config.jevBaseURL ?? "" },
                        set: { config.jevBaseURL = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                    )).labelsHidden().textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Jev model (optional)").font(.caption).foregroundStyle(.secondary)
                    TextField("laya", text: Binding(
                        get: { config.jevModel ?? "" },
                        set: { config.jevModel = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                    )).labelsHidden().textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("TypeSafe API key").font(.caption).foregroundStyle(.secondary)
                    SecureField("TypeSafe API key", text: Binding(
                        get: { config.typesafeApiKey ?? "" },
                        set: { config.typesafeApiKey = $0 }
                    )).labelsHidden().textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("OpenRouter API key").font(.caption).foregroundStyle(.secondary)
                    SecureField("OpenRouter API key", text: Binding(
                        get: { config.openrouterApiKey ?? "" },
                        set: { config.openrouterApiKey = $0 }
                    )).labelsHidden().textFieldStyle(.roundedBorder)
                }
            }

            Divider()

            Section("Replies & writing") {
                settingPicker("Provider", selection: $config.writerProvider,
                              options: [("anthropic", "Anthropic"), ("openrouter", "OpenRouter"), ("openai", "OpenAI / Local")])

                if config.writerProvider == "anthropic" {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Anthropic API key").font(.caption).foregroundStyle(.secondary)
                        SecureField("Anthropic API key", text: Binding(
                            get: { config.apiKey ?? "" },
                            set: { config.apiKey = $0 }
                        )).labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Claude model").font(.caption).foregroundStyle(.secondary)
                        TextField("Claude model", text: $config.model).labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    settingPicker("Effort", selection: $config.effort,
                                  options: [("low", "Low"), ("medium", "Medium"), ("high", "High")])
                } else if config.writerProvider == "openrouter" {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Model").font(.caption).foregroundStyle(.secondary)
                        TextField("Model", text: $config.model).labelsHidden().textFieldStyle(.roundedBorder)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Base URL").font(.caption).foregroundStyle(.secondary)
                        TextField("Base URL", text: Binding(
                            get: { config.openaiBaseURL ?? "http://localhost:11434/v1" },
                            set: { config.openaiBaseURL = $0 }
                        )).labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Model").font(.caption).foregroundStyle(.secondary)
                        TextField("Model", text: Binding(
                            get: { config.openaiModel ?? "llama3.2" },
                            set: { config.openaiModel = $0 }
                        )).labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Brain & Chat model (optional)").font(.caption).foregroundStyle(.secondary)
                        TextField("Same as writer model", text: Binding(
                            get: { config.openaiBrainModel ?? "" },
                            set: { config.openaiBrainModel = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                        )).labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    Toggle("Enforce JSON mode", isOn: $config.openaiJSONMode)
                    Text("Turn off for reasoning models (e.g. Inkling 2 Mini) whose thinking is truncated by response_format.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("API key (optional for local)").font(.caption).foregroundStyle(.secondary)
                        SecureField("API key (optional for local)", text: Binding(
                            get: { config.openaiApiKey ?? "" },
                            set: { config.openaiApiKey = $0 }
                        )).labelsHidden().textFieldStyle(.roundedBorder)
                    }
                }
            }


        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var streamTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Live stream", isOn: $config.liveStream)
            Toggle("Microphone transcript", isOn: $config.studioMic)
            Text("Live chat sends recent stream text and transcripts to your selected provider. Chat history is saved on this Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Password managers, Incognito/Private windows, and sensitive fields are automatically blacked out.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Button("View Live Stream") { NSWorkspace.shared.open(Paths.streamBuffer) }
                Button("Last Jev Decision") { NSWorkspace.shared.open(Paths.lastJev) }
                Button("Open Log") { NSWorkspace.shared.open(Paths.log) }
            }


        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var telemetryTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Last 500 events")
                    .font(.headline)
                Spacer()
                Button("Refresh") {
                    telemetry = TelemetrySummary.compute(from: TelemetryStore.recent())
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                GridRow {
                    metricCard("Shown", "\(telemetry.shown)")
                    metricCard("Accepted", "\(telemetry.accepted)")
                    metricCard("Accept Rate", String(format: "%.0f%%", telemetry.acceptRate * 100))
                }
                GridRow {
                    metricCard("p50 Latency", "\(telemetry.p50LatencyMs) ms")
                    metricCard("p95 Latency", "\(telemetry.p95LatencyMs) ms")
                    metricCard("Suppressed", "\(telemetry.suppressed)")
                }
            }

            if !telemetry.p50BySource.isEmpty {
                Divider()
                Text("Median latency by source")
                    .font(.subheadline.weight(.medium))
                ForEach(telemetry.p50BySource.sorted(by: { $0.key < $1.key }), id: \.key) { src, ms in
                    HStack {
                        Text(src)
                            .font(.system(.body, design: .monospaced))
                        Spacer()
                        Text("\(ms) ms")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text("Stored locally at ~/.prefill/telemetry.jsonl (no field text or secrets logged).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metricCard(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.weight(.semibold).monospacedDigit())
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    private func settingPicker<Value: Hashable>(_ title: String, selection: Binding<Value>, options: [(Value, String)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Menu {
                ForEach(options.indices, id: \.self) { index in
                    Button(options[index].1) { selection.wrappedValue = options[index].0 }
                }
            } label: {
                HStack(spacing: 12) {
                    Text(options.first(where: { $0.0 == selection.wrappedValue })?.1 ?? title)
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel(title)
        }
    }

    private var saveFooter: some View {
        HStack(spacing: 8) {
            if let onPermissions { Button("Permissions", action: onPermissions) }
            Spacer(minLength: 0)
            Button(savedBanner ? "Saved" : "Save") {
                config.excludedApps = SettingsStore.shared.current.excludedApps
                SettingsStore.shared.save(config)
                onApply(config)
                savedBanner = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { savedBanner = false }
            }
            .keyboardShortcut(.defaultAction)
            if onPermissions != nil {
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }
}

// MARK: - Onboarding & Permissions Window (Scrawl-style live 0.5s permission checks)

@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?
    private let onOpenSettings: () -> Void

    init(onOpenSettings: @escaping () -> Void) {
        self.onOpenSettings = onOpenSettings
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = OnboardingView(onOpenSettings: onOpenSettings) { [weak self] in
            self?.window?.close()
        }
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 470),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        w.title = "Prefill Permissions"
        w.contentView = NSHostingView(rootView: view)
        w.center()
        w.isReleasedWhenClosed = false
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct OnboardingView: View {
    @State private var axTrusted = AXIsProcessTrusted()
    @State private var screenGranted = CGPreflightScreenCaptureAccess()
    @State private var micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var contactsGranted = CNContactStore.authorizationStatus(for: .contacts) == .authorized
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 8) {
                permissionRow(
                    title: "Accessibility",
                    subtitle: "Required — reads focused fields, cursor position, and inserts accepted suggestions.",
                    granted: axTrusted,
                    actionTitle: "Open Accessibility"
                ) {
                    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(u)
                    }
                }

                permissionRow(
                    title: "Contacts",
                    subtitle: "Optional — fills your profile with your contact details.",
                    granted: contactsGranted,
                    actionTitle: "Allow Contacts"
                ) {
                    // macOS asks only once; after a refusal the switch is in System Settings.
                    if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
                        CNContactStore().requestAccess(for: .contacts) { _, _ in }
                    } else if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") {
                        NSWorkspace.shared.open(u)
                    }
                }

                permissionRow(
                    title: "Screen Recording",
                    subtitle: "Optional — reads on-screen text when Accessibility exposes none, and notices screen changes.",
                    granted: screenGranted,
                    actionTitle: "Open Screen Recording"
                ) {
                    CGRequestScreenCaptureAccess()
                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(u)
                    }
                }

                permissionRow(
                    title: "Microphone",
                    subtitle: "Optional — transcribes your microphone on this Mac.",
                    granted: micGranted,
                    actionTitle: "Allow Mic"
                ) {
                    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    } else if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(u)
                    }
                }
            }

            Spacer()

            HStack {
                Button("Settings…") {
                    onClose()
                    onOpenSettings()
                }
                Spacer()
                Button("Done") { onClose() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500, height: 470)
        .onChange(of: contactsGranted) { _, granted in
            if granted { Profile.ensure() }
        }
        .onReceive(timer) { _ in
            axTrusted = AXIsProcessTrusted()
            screenGranted = CGPreflightScreenCaptureAccess()
            micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            contactsGranted = CNContactStore.authorizationStatus(for: .contacts) == .authorized
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? .green : .secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !granted {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}
