import AppKit
import AutocompleteCore
import PrefillBridge
import SwiftUI
import UniformTypeIdentifiers

struct AppSuggestionSettings: View {
    @ObservedObject var control: AppFieldControl
    let excludedApps: [String]
    let onEnable: (String) -> Void
    @State private var search = ""
    @State private var runningApps: [String] = []

    private var apps: [(id: String, name: String, url: URL?)] {
        let ids = Set(runningApps).union(control.knownApps).union(control.pausedApps.keys).union(excludedApps)
        return ids.filter { $0 != Bundle.main.bundleIdentifier }.map { id in
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
            return (id: id, name: name, url: url)
        }.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Search apps", text: $search).textFieldStyle(.roundedBorder)
            ForEach(apps, id: \.id) { app in
                let protected = PrefillCompatibility.store(excludedApps: []).policy(for: AppTarget(bundleIdentifier: app.id, appName: app.name)).excludesSecureField
                let expiry = control.pausedApps[app.id]
                let paused = control.isPaused(app.id)
                let off = excludedApps.contains(app.id) || (paused && expiry == .distantFuture)
                HStack(spacing: 8) {
                    if let url = app.url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 22, height: 22)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).lineLimit(1)
                        if paused, !off, let expiry {
                            Text("Until \(expiry.formatted(date: .omitted, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    Menu(protected ? "Protected" : off ? "Off" : paused ? "Paused" : "On") {
                        Button("On") { onEnable(app.id); control.setPause(nil, for: app.id) }
                        Button("Pause for 1 hour") { onEnable(app.id); control.setPause(3600, for: app.id) }
                        Button("Off") { control.setPause(.infinity, for: app.id) }
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .padding(.leading, 10).padding(.trailing, 30)
                    .frame(width: 108, height: 28)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(alignment: .trailing) {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                            .padding(.trailing, 12).allowsHitTesting(false)
                    }
                    .disabled(protected)
                    .accessibilityLabel("Suggestions in \(app.name)")
                }
            }
            Button("Add app") {
                let picker = NSOpenPanel()
                picker.allowedContentTypes = [.applicationBundle]
                picker.directoryURL = URL(fileURLWithPath: "/Applications")
                picker.canChooseDirectories = false
                picker.allowsMultipleSelection = false
                if picker.runModal() == .OK, let url = picker.url, let id = Bundle(url: url)?.bundleIdentifier { control.addApp(id) }
            }
        }
        .onAppear { refreshRunningApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshRunningApps() }
    }
    private func refreshRunningApps() {
        runningApps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier)
    }
}
