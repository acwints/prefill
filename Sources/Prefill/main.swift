import PrefillBridge
import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let controller = Controller()
    private lazy var chat = Chat(stream: controller.stream)
    var item: NSStatusItem!
    private let panel = NSPopover()
    private var quickMenu: NSMenu?
    let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let pauseItem = NSMenuItem(title: "Pause Prefill", action: nil, keyEquivalent: "")
    let resumeItem = NSMenuItem(title: "Resume Prefill", action: #selector(resumePrefill), keyEquivalent: "")
    let pauseModel = PauseModel()
    let pauseAppItem = NSMenuItem(title: "Pause in this app for 1 hour", action: #selector(toggleAppSuggestions), keyEquivalent: "")
    let enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
    let onAirItem = NSMenuItem(title: "On Air (Live Stream)", action: #selector(toggleOnAir), keyEquivalent: "")
    let studioMicItem = NSMenuItem(title: "Studio Mic (Live Transcript)", action: #selector(toggleStudioMic), keyEquivalent: "")
    let learnItem = NSMenuItem(title: "Learn from Typing", action: #selector(toggleLearn), keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")

    private lazy var settingsWindow = SettingsWindowController { [weak self] cfg in
        self?.syncMenuWithConfig(cfg)
        self?.controller.applyConfig(cfg)
    }

    private lazy var onboardingWindow = OnboardingWindowController { [weak self] in
        self?.settingsWindow.show()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        Paths.ensure()
        Profile.ensure()

        SettingsStore.shared.startWatching()
        let cfg = SettingsStore.shared.current
        NotificationCenter.default.addObserver(forName: SettingsStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let c = SettingsStore.shared.current
                self.syncMenuWithConfig(c)
                self.controller.applyConfig(c)
            }
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(enabled: true, onAir: cfg.liveStream, hasWarning: false)

        let menu = NSMenu()
        // Otherwise AppKit turns every item with an action back on when the menu opens.
        menu.autoenablesItems = false
        statusLine.isEnabled = false
        statusLine.isHidden = true
        menu.addItem(statusLine)
        let pauseMenu = NSMenu()
        for option in PauseOption.allCases {
            let it = NSMenuItem(title: option.title, action: #selector(pauseFromMenu(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = option.rawValue
            pauseMenu.addItem(it)
        }
        pauseItem.submenu = pauseMenu
        menu.addItem(pauseItem)
        resumeItem.target = self
        menu.addItem(resumeItem)
        menu.addItem(.separator())
        enabledItem.target = self
        enabledItem.state = .on
        menu.addItem(enabledItem)
        pauseAppItem.target = self
        menu.addItem(pauseAppItem)
        onAirItem.target = self
        onAirItem.state = cfg.liveStream ? .on : .off
        menu.addItem(onAirItem)
        studioMicItem.target = self
        studioMicItem.state = cfg.studioMic ? .on : .off
        menu.addItem(studioMicItem)
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(.separator())
        learnItem.target = self
        learnItem.state = cfg.learn ? .on : .off
        menu.addItem(learnItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettingsWindow), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Welcome & Permissions…", action: #selector(openOnboarding), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Edit Profile", action: #selector(openProfile), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Brain Folder", action: #selector(openBrain), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Update Brain Now", action: #selector(updateBrain), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "View Live Stream", action: #selector(openStream), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Last Prompt", action: #selector(openPrompt), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Last Jev Decision", action: #selector(openJev), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Edit Raw config.json", action: #selector(openRawConfig), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Log", action: #selector(openLog), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Prefill", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quickMenu = menu
        panel.delegate = self
        chat.onUnread = { [weak self] in
            guard let self else { return }
            self.updateStatusIcon(enabled: self.controller.enabled, onAir: self.controller.stream.onAir, hasWarning: !self.controller.status.isEmpty)
        }
        panel.behavior = .transient
        panel.contentSize = NSSize(width: 380, height: 526)
        panel.contentViewController = NSHostingController(rootView: MenuBarPanel(
            chat: chat,
            pause: pauseModel,
            appControl: controller.fieldControl,
            onApply: { [weak self] cfg in
                self?.syncMenuWithConfig(cfg)
                self?.controller.applyConfig(cfg)
            },
            onPermissions: { [weak self] in
                self?.panel.performClose(nil)
                self?.onboardingWindow.show()
            }
        ))
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        controller.onStatus = { [weak self] _ in self?.refreshPauseUI() }
        controller.onPauseChange = { [weak self] in self?.refreshPauseUI() }
        pauseModel.onPause = { [weak self] option in self?.controller.pause(until: option.endDate()) }
        pauseModel.onResume = { [weak self] in self?.controller.resume() }
        controller.start()
        controller.restorePause()
        refreshPauseUI()

        // Only open onboarding automatically if Accessibility is not yet granted.
        if !AXIsProcessTrusted() {
            onboardingWindow.show()
        }

        // Ask for Screen Recording once per install so Prefill appears in System Settings' list.
        let askedKey = "prefill.askedScreenCapture"
        if !CGPreflightScreenCaptureAccess(), !UserDefaults.standard.bool(forKey: askedKey) {
            UserDefaults.standard.set(true, forKey: askedKey)
            CGRequestScreenCaptureAccess()
        }
    }

    private func syncMenuWithConfig(_ cfg: Config) {
        onAirItem.state = cfg.liveStream ? .on : .off
        studioMicItem.state = cfg.studioMic ? .on : .off
        learnItem.state = cfg.learn ? .on : .off
        updateStatusIcon(enabled: controller.enabled, onAir: cfg.liveStream, hasWarning: !controller.status.isEmpty)
    }

    private func updateStatusIcon(enabled: Bool, onAir: Bool, hasWarning: Bool) {
        item.button?.image = PrefillIdentity.menuBarIcon(unread: chat.unread)
        item.button?.appearsDisabled = !enabled || hasWarning || controller.isPaused
    }

    private func refreshPauseUI() {
        let paused = controller.isPaused
        let until = paused ? PauseState.until : nil
        chat.suspended = paused
        pauseModel.until = until
        pauseItem.isHidden = paused
        resumeItem.isHidden = !paused
        enabledItem.isEnabled = !paused
        pauseAppItem.isHidden = paused
        let line = paused ? PauseModel.label(until) : controller.status
        statusLine.title = line
        statusLine.isHidden = line.isEmpty
        updateStatusIcon(enabled: controller.enabled, onAir: controller.stream.onAir, hasWarning: !controller.status.isEmpty)
    }

    @objc func pauseFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let option = PauseOption(rawValue: raw) else { return }
        controller.pause(until: option.endDate())
    }

    @objc func resumePrefill() { controller.resume() }

    func popoverDidShow(_ notification: Notification) { chat.panelOpen = true }
    func popoverDidClose(_ notification: Notification) { chat.panelOpen = false }

    @objc private func togglePanel() {
        guard let button = item.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp, let quickMenu {
            let appName = controller.fieldControl.currentAppName
            pauseAppItem.isEnabled = !appName.isEmpty
            pauseAppItem.title = controller.fieldControl.isCurrentAppPaused ? "Resume Prefill in \(appName)" : "Pause Prefill in \(appName) for 1 hour"
            panel.performClose(nil)
            item.menu = quickMenu
            button.performClick(nil)
            item.menu = nil
        } else if panel.isShown {
            panel.performClose(nil)
        } else {
            panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            panel.contentViewController?.view.window?.makeKey()
        }
    }

    @objc func toggleAppSuggestions() { controller.fieldControl.toggleCurrentApp() }

    @objc func toggleEnabled() {
        guard !controller.isPaused else { return }
        controller.enabled.toggle()
        enabledItem.state = controller.enabled ? .on : .off
        updateStatusIcon(enabled: controller.enabled, onAir: controller.stream.onAir, hasWarning: !controller.status.isEmpty)
    }

    @objc func toggleOnAir() {
        var c = SettingsStore.shared.current
        c.liveStream.toggle()
        SettingsStore.shared.save(c)
        controller.applyConfig(c)
        syncMenuWithConfig(c)
    }

    @objc func toggleStudioMic() {
        var c = SettingsStore.shared.current
        c.studioMic.toggle()
        SettingsStore.shared.save(c)
        controller.applyConfig(c)
        syncMenuWithConfig(c)
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { Log.write("login item: \(error)") }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc func toggleLearn() {
        var c = SettingsStore.shared.current
        c.learn.toggle()
        SettingsStore.shared.save(c)
        learnItem.state = c.learn ? .on : .off
    }

    @objc func openSettingsWindow() { settingsWindow.show() }
    @objc func openOnboarding() { onboardingWindow.show() }
    @objc func openProfile() { NSWorkspace.shared.open(Brain.me) }
    @objc func openBrain() { NSWorkspace.shared.open(Brain.dir) }
    @objc func updateBrain() { DispatchQueue.global(qos: .utility).async { Brain.consolidateIfDue(force: true) } }
    @objc func openRawConfig() { NSWorkspace.shared.open(Paths.config) }
    @objc func openStream() {
        if !FileManager.default.fileExists(atPath: Paths.streamBuffer.path) {
            try? "(Live stream buffer is empty)\n".write(to: Paths.streamBuffer, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(Paths.streamBuffer)
    }
    @objc func openPrompt() { NSWorkspace.shared.open(Paths.lastPrompt) }
    @objc func openJev() { NSWorkspace.shared.open(Paths.lastJev) }
    @objc func openLog() { NSWorkspace.shared.open(Paths.log) }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
