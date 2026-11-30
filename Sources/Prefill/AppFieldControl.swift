import AppKit
import PrefillBridge
import SwiftUI

@MainActor
final class AppFieldControl: NSObject, ObservableObject {
    @Published private(set) var revision = 0
    @Published private(set) var knownApps = Set(UserDefaults.standard.stringArray(forKey: "suggestions.knownApps") ?? [])
    private final class Model: ObservableObject {
        @Published var app = ""
        @Published var paused = false
    }
    private struct Badge: NSViewRepresentable {
        @ObservedObject var model: Model
        let open: (NSButton) -> Void
        private static let activeImage = makeImage(paused: false)
        private static let pausedImage = makeImage(paused: true)
        private static func makeImage(paused: Bool) -> NSImage {
            let image = ImageRenderer(content:
                AgentAvatar(size: 20)
                    .saturation(paused ? 0 : 1)
                    .opacity(paused ? 0.6 : 1)
                    .overlay(alignment: .bottomTrailing) {
                        if paused {
                            Image(systemName: "pause.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.primary, .background)
                        }
                    }
                    .padding(3)
            )
            image.scale = 2
            return image.nsImage ?? NSImage(size: NSSize(width: 26, height: 26))
        }
        final class Coordinator: NSObject {
            var open: (NSButton) -> Void
            init(open: @escaping (NSButton) -> Void) { self.open = open }
            @objc func clicked(_ sender: NSButton) { open(sender) }
        }
        func makeCoordinator() -> Coordinator { Coordinator(open: open) }
        func makeNSView(context: Context) -> NSButton {
            let button = NSButton()
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.setButtonType(.momentaryChange)
            button.target = context.coordinator
            button.action = #selector(Coordinator.clicked(_:))
            return button
        }
        func updateNSView(_ button: NSButton, context: Context) {
            context.coordinator.open = open
            button.image = model.paused ? Self.pausedImage : Self.activeImage
            button.toolTip = "Prefill for \(model.app)\(model.paused ? " · paused" : "")"
            button.setAccessibilityLabel(button.toolTip)
        }
    }

    var onChange: (() -> Void)?
    private(set) var isInteracting = false
    private var menuChanged = false
    var onMenuClosed: (() -> Void)?
    var controlView: AnyView { AnyView(Badge(model: model, open: { [weak self] button in self?.openMenu(button) }).frame(width: 28, height: 28)) }
    private let model = Model()
    private var bundleID = ""
    private var pauses: AppSuggestionPauses
    private var expiryTimer: Timer?
    private let key = "suggestions.appPauses"
    override init() {
        pauses = UserDefaults.standard.data(forKey: "suggestions.appPauses")
            .flatMap { try? JSONDecoder().decode(AppSuggestionPauses.self, from: $0) } ?? AppSuggestionPauses()
        super.init()
        scheduleExpiry()
    }
    func isPaused(_ bundleID: String) -> Bool { pauses.isPaused(bundleID) }
    var pausedApps: [String: Date] { pauses.until }
    func addApp(_ bundleID: String) {
        if knownApps.insert(bundleID).inserted { UserDefaults.standard.set(Array(knownApps), forKey: "suggestions.knownApps") }
    }
    var currentAppName: String { model.app }
    var isCurrentAppPaused: Bool { isPaused(bundleID) }
    func configure(bundleID: String, appName: String) {
        guard !isInteracting else { return }
        self.bundleID = bundleID
        addApp(bundleID)
        if model.app != appName { model.app = appName }
        let paused = isPaused(bundleID)
        if model.paused != paused { model.paused = paused }
    }
    func toggleCurrentApp() {
        setPause(isCurrentAppPaused ? nil : 3600)
    }
    private func openMenu(_ button: NSButton) {
        guard !isInteracting else { return }
        isInteracting = true
        menuChanged = false
        let menu = NSMenu()
        menu.addItem(withTitle: "Suggestions in \(model.app)", action: nil, keyEquivalent: "")
        if model.paused {
            let item = menu.addItem(withTitle: "Resume", action: #selector(menuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = "resume"
        } else {
            for (title, interval) in [("Pause for 1 hour", 3600.0), ("Turn off in this app", Double.infinity)] {
                let item = menu.addItem(withTitle: title, action: #selector(menuAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = NSNumber(value: interval)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: button)
        isInteracting = false
        if menuChanged { onChange?() }
        onMenuClosed?()
    }
    @objc private func menuAction(_ sender: NSMenuItem) {
        setPause((sender.representedObject as? NSNumber)?.doubleValue)
    }
    func setPause(_ interval: TimeInterval?, for appID: String? = nil) {
        let bundleID = appID ?? self.bundleID
        guard !bundleID.isEmpty else { return }
        addApp(bundleID)
        if let interval {
            pauses.pause(bundleID, until: interval.isInfinite ? .distantFuture : Date().addingTimeInterval(interval))
        } else {
            pauses.resume(bundleID)
        }
        if let data = try? JSONEncoder().encode(pauses) { UserDefaults.standard.set(data, forKey: key) }
        model.paused = isPaused(self.bundleID)
        revision += 1
        scheduleExpiry()
        if isInteracting { menuChanged = true } else { onChange?() }
    }
    private func scheduleExpiry() {
        expiryTimer?.invalidate()
        guard let next = pauses.until.values.filter({ $0 > Date() && $0 != .distantFuture }).min() else { return }
        expiryTimer = Timer.scheduledTimer(withTimeInterval: max(0.1, next.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.model.paused = self.isPaused(self.bundleID)
                self.revision += 1
                if self.isInteracting { self.menuChanged = true } else { self.onChange?() }
                self.scheduleExpiry()
            }
        }
    }
}
