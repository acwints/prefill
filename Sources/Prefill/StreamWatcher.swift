import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import MacContextCapture
import PrefillBridge
import ScreenCaptureKit

/// Cached snapshot of the frontmost window's visible text and discovered empty inputs,
/// used both for zero-wait click context and for hover-proximity speculative pre-warming.
struct PageSnapshot: Sendable {
    var bundleID: String
    var appName: String
    var windowTitle: String
    var url: String?
    var text: String
    var fields: [DiscoveredField]
    var capturedAt: Date
}

/// Ambient 1-viewer stream watcher: maintains Prefill's rolling 30-minute working memory across apps
/// using workspace focus events, Scrawl's 8×6 luma scene-transition diff, optional Scrawl capture
/// ingestion, and optional on-device Studio Mic transcription.
@MainActor
final class StreamWatcher: NSObject {
    let buffer = StreamBuffer(retentionSeconds: 1800, maxEvents: 120, maxTextPerEvent: 800)
    let studioAudio = StudioAudio()
    private(set) var latestPage: PageSnapshot?

    var onAir = true {
        didSet {
            guard onAir != oldValue else { return }
            if onAir {
                startTimersAndAudio()
                captureFrontmostWindow(kind: .windowFocus)
            } else {
                stopTimersAndAudio()
            }
        }
    }

    var studioMicEnabled = false {
        didSet {
            guard studioMicEnabled != oldValue else { return }
            syncStudioAudio()
        }
    }

    var onAudioStatus: ((String?) -> Void)?
    /// Fired when a new or updated screen event lands on a window so the controller
    /// can speculatively pre-warm drafts before the user clicks into the input box.
    var onScreenEvent: ((StreamEvent) -> Void)?
    /// Fired whenever a fresh `PageSnapshot` (visible text + discovered empty input rects) is ready.
    var onPageSnapshot: ((PageSnapshot) -> Void)?

    private var running = false
    private var sceneTimer: Timer?
    private var scrawlTimer: Timer?
    private var lastWindowKey = ""
    private var lastThumbnail: LumaThumbnail?
    private var sceneCheckInFlight = false
    private var seenScrawlBundles = Set<String>()
    private var seenArrowclipRecordings = Set<String>()
    private let work = DispatchQueue(label: "prefill.stream", qos: .utility)

    override init() {
        super.init()
        studioAudio.onTranscript = { [weak self] text in
            guard let self, self.onAir else { return }
            if self.buffer.append(StreamEvent(
                kind: .speech,
                app: "Studio",
                bundleID: "prefill.mic",
                text: text
            )) {
                self.persistSnapshot()
            }
        }
        studioAudio.onStatus = { [weak self] msg in
            self?.onAudioStatus?(msg)
        }
    }

    func start() {
        guard !running else { return }
        running = true
        seedExistingScrawlBundles()
        seenArrowclipRecordings.formUnion(ArrowclipRecordings.folderNames())
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(appDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        if onAir {
            startTimersAndAudio()
            captureFrontmostWindow(kind: .windowFocus)
        }
    }

    func stop() {
        guard running else { return }
        running = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        stopTimersAndAudio()
    }

    func recentContext(maxChars: Int = 4000) -> String {
        guard onAir else { return "" }
        return buffer.renderForPrompt(maxChars: maxChars)
    }

    /// Adds Arrowclip recordings made since the last check to the rolling stream. Called on a timer and
    /// right away when a recording is pasted.
    func ingestArrowclipRecordings() {
        guard onAir else { return }
        for folder in ArrowclipRecordings.folderNames() where !seenArrowclipRecordings.contains(folder) {
            guard let meta = ArrowclipRecordings.metadata(folder: folder) else { continue }
            seenArrowclipRecordings.insert(folder)
            let event = StreamEvent(
                kind: .recording,
                app: meta.sourceApp.isEmpty ? "Arrowclip" : meta.sourceApp,
                bundleID: meta.sourceBundleID,
                windowTitle: meta.sourceWindowTitle,
                text: ArrowclipRecordings.summary(meta)
            )
            if buffer.append(event) {
                persistSnapshot()
                Log.write("stream: ingested Arrowclip recording \(folder)")
            }
        }
    }

    private func startTimersAndAudio() {
        guard running else { return }
        if sceneTimer == nil {
            let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.pollSceneChange()
                }
            }
            t.tolerance = 0.5
            RunLoop.main.add(t, forMode: .common)
            sceneTimer = t
        }
        if scrawlTimer == nil {
            let t = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.pollScrawlCaptures()
                    self?.ingestArrowclipRecordings()
                }
            }
            t.tolerance = 2.0
            RunLoop.main.add(t, forMode: .common)
            scrawlTimer = t
        }
        syncStudioAudio()
    }

    private func stopTimersAndAudio() {
        sceneTimer?.invalidate()
        sceneTimer = nil
        scrawlTimer?.invalidate()
        scrawlTimer = nil
        lastThumbnail = nil
        studioAudio.stop()
    }

    private func syncStudioAudio() {
        if running && onAir && studioMicEnabled {
            studioAudio.start()
        } else {
            studioAudio.stop()
        }
    }

    @objc private func appDidActivate(_ note: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.onAir else { return }
            self.lastThumbnail = nil
            // Small delay lets window title / tab settle after Cmd-Tab.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard self.onAir else { return }
            self.captureFrontmostWindow(kind: .windowFocus)
        }
    }

    private func pollSceneChange() {
        guard onAir, !sceneCheckInFlight, AXIsProcessTrusted() else { return }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid(),
              let bundleID = app.bundleIdentifier else { return }

        let excluded = SettingsStore.shared.current.excludedApps
        let windowTitle = focusedWindowTitle(pid: app.processIdentifier) ?? ""
        if StreamBuffer.isPrivateScene(bundleID: bundleID, windowTitle: windowTitle, excludedApps: excluded) {
            lastThumbnail = nil
            return
        }

        // First: detect title/tab switch even without Screen Recording permission.
        let key = "\(bundleID)|\(windowTitle)"
        if key != lastWindowKey {
            lastWindowKey = key
            lastThumbnail = nil
            captureFrontmostWindow(kind: .windowFocus)
            return
        }

        // Second: if Screen Recording is already granted, use Scrawl's 8×6 luma block diff
        // to detect meaningful visual changes inside the same window (e.g. incoming Slack messages).
        guard CGPreflightScreenCaptureAccess() else { return }
        sceneCheckInFlight = true
        let pid = app.processIdentifier
        let appName = app.localizedName ?? bundleID
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900

        Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in self?.sceneCheckInFlight = false }
            }
            guard let thumb = await Self.captureWindowThumbnail(pid: pid) else { return }
            let changed: Bool = await MainActor.run { [weak self] in
                guard let self, self.onAir else { return false }
                defer { self.lastThumbnail = thumb }
                guard let prev = self.lastThumbnail else { return false }
                return SceneDiff.isSignificantChange(from: prev, to: thumb)
            }
            guard changed else { return }

            let extracted = await Self.extractVisibleContent(pid: pid, primaryScreenHeight: primaryHeight)
            guard !extracted.text.isEmpty || !extracted.fields.isEmpty else { return }
            await MainActor.run { [weak self] in
                guard let self, self.onAir else { return }
                let snap = PageSnapshot(
                    bundleID: bundleID,
                    appName: appName,
                    windowTitle: windowTitle,
                    url: extracted.url,
                    text: extracted.text,
                    fields: extracted.fields,
                    capturedAt: Date()
                )
                self.latestPage = snap
                self.onPageSnapshot?(snap)

                let event = StreamEvent(
                    kind: .screenChange,
                    app: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    url: extracted.url,
                    text: extracted.text
                )
                if self.buffer.append(event, excludedApps: excluded) {
                    self.persistSnapshot()
                    self.onScreenEvent?(event)
                }
            }
        }
    }

    private func captureFrontmostWindow(kind: StreamEventKind) {
        guard onAir, AXIsProcessTrusted() else { return }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid(),
              let bundleID = app.bundleIdentifier else { return }

        let excluded = SettingsStore.shared.current.excludedApps
        let pid = app.processIdentifier
        let appName = app.localizedName ?? bundleID
        let windowTitle = focusedWindowTitle(pid: pid) ?? ""
        lastWindowKey = "\(bundleID)|\(windowTitle)"

        if StreamBuffer.isPrivateScene(bundleID: bundleID, windowTitle: windowTitle, excludedApps: excluded) {
            latestPage = nil
            return
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        work.async { [weak self] in
            let snippet = Self.readWindowAXSnippet(pid: pid, maxChars: 900, maxNodes: 400, primaryScreenHeight: primaryHeight)
            Task { @MainActor [weak self] in
                guard let self, self.onAir else { return }
                let snap = PageSnapshot(
                    bundleID: bundleID,
                    appName: appName,
                    windowTitle: windowTitle,
                    url: snippet.url,
                    text: snippet.text,
                    fields: snippet.fields,
                    capturedAt: Date()
                )
                self.latestPage = snap
                self.onPageSnapshot?(snap)

                let event = StreamEvent(
                    kind: kind,
                    app: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    url: snippet.url,
                    text: snippet.text
                )
                if self.buffer.append(event, excludedApps: excluded) {
                    self.persistSnapshot()
                    self.onScreenEvent?(event)
                }
            }
        }
    }

    private func focusedWindowTitle(pid: pid_t) -> String? {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        guard let win = appEl.element(kAXFocusedWindowAttribute) else { return nil }
        return win.string(kAXTitleAttribute)
    }

    // MARK: - Scrawl capture ingestion

    private static var scrawlCapturesDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/scrawl/captures")
    }

    private func seedExistingScrawlBundles() {
        let dir = Self.scrawlCapturesDir
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for e in entries where e.hasSuffix(".scrawl") {
            seenScrawlBundles.insert(e)
        }
    }

    private func pollScrawlCaptures() {
        guard onAir else { return }
        let dir = Self.scrawlCapturesDir
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for entry in entries where entry.hasSuffix(".scrawl") && !seenScrawlBundles.contains(entry) {
            let summaryURL = dir.appendingPathComponent(entry).appendingPathComponent("summary.md")
            guard let summary = try? String(contentsOf: summaryURL, encoding: .utf8),
                  !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            seenScrawlBundles.insert(entry)
            let event = StreamEvent(
                kind: .scrawlCapture,
                app: "Scrawl",
                bundleID: "com.kitlangton.scrawl",
                windowTitle: entry,
                text: String(summary.prefix(700))
            )
            if buffer.append(event) {
                persistSnapshot()
                Log.write("stream: ingested Scrawl capture \(entry)")
            }
        }
    }

    private func persistSnapshot() {
        let rendered = buffer.renderForPrompt(maxChars: 12000)
        work.async {
            try? (rendered.isEmpty ? "(Live stream buffer is empty)\n" : rendered + "\n")
                .write(to: Paths.streamBuffer, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Lightweight screen + AX sampling

    private nonisolated static func captureWindowThumbnail(pid: pid_t) async -> LumaThumbnail? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return nil
        }
        let matching = content.windows.filter {
            $0.owningApplication?.processID == pid && $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width > 80 && $0.frame.height > 80
        }
        guard let window = matching.max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) }) else {
            return nil
        }
        let cfg = SCStreamConfiguration()
        cfg.width = 128
        cfg.height = 72
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else {
            return nil
        }
        return SceneDiff.thumbnail(from: image)
    }

    private nonisolated static func extractVisibleContent(
        pid: pid_t,
        primaryScreenHeight: CGFloat
    ) async -> (url: String?, text: String, fields: [DiscoveredField]) {
        let ax = readWindowAXSnippet(pid: pid, maxChars: 900, maxNodes: 400, primaryScreenHeight: primaryScreenHeight)
        if ax.text.count >= 40 {
            return ax
        }
        if CGPreflightScreenCaptureAccess() {
            let capturer = ScreenCaptureKitWindowTextCapturer()
            if let ocr = try? await capturer.captureWindowText(pid: pid, fieldText: "", maxLines: 20, maxChars: 800),
               !ocr.isEmpty {
                return (ax.url, ocr, ax.fields)
            }
        }
        return ax
    }

    private nonisolated static func readWindowAXSnippet(
        pid: pid_t,
        maxChars: Int,
        maxNodes: Int,
        primaryScreenHeight: CGFloat
    ) -> (url: String?, text: String, fields: [DiscoveredField]) {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        guard let win = appEl.element(kAXFocusedWindowAttribute) else { return (nil, "", []) }

        let deadline = Date().addingTimeInterval(0.20)
        var queue: [AXUIElement] = [win]
        var visited = 0
        var url: String?
        var lines: [String] = []
        var fields: [DiscoveredField] = []
        var used = 0

        let attrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXURLAttribute, kAXChildrenAttribute]
        let inputRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

        while !queue.isEmpty, visited < maxNodes, Date() < deadline {
            let el = queue.removeFirst()
            visited += 1
            let v = el.multi(attrs)
            let role = v[0] as? String ?? ""
            let subrole = v[1] as? String
            if subrole == AXRoles.secure || role == AXRoles.secure { continue }

            if role == "AXWebArea", url == nil {
                if let u = v[4] as? URL { url = u.absoluteString }
                else if let s = v[4] as? String, !s.isEmpty { url = s }
            }

            if role == "AXStaticText", used < maxChars {
                let raw = (v[2] as? String) ?? (v[3] as? String) ?? ""
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count >= 3, trimmed != lines.last {
                    lines.append(trimmed)
                    used += trimmed.count + 1
                }
            }

            if inputRoles.contains(role), fields.count < 12 {
                if let axRect = el.frame, axRect.width >= 40, axRect.height >= 16, axRect.width < 2400 {
                    let placeholder = el.string(kAXPlaceholderValueAttribute) ?? ""
                    let desc = el.string(kAXDescriptionAttribute) ?? ""
                    let title = (v[3] as? String) ?? ""
                    let label = !desc.isEmpty ? desc : (!title.isEmpty ? title : placeholder)
                    let rawVal = ((v[2] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let isEmpty = rawVal.isEmpty || (!placeholder.isEmpty && rawVal == placeholder)
                    let cocoaRect = CGRect(
                        x: axRect.origin.x,
                        y: primaryScreenHeight - axRect.origin.y - axRect.height,
                        width: axRect.width,
                        height: axRect.height
                    )
                    fields.append(DiscoveredField(
                        role: role,
                        subrole: subrole,
                        label: label,
                        placeholder: placeholder,
                        cocoaRect: cocoaRect,
                        isEmpty: isEmpty
                    ))
                }
            }

            if let kids = v[5] as? [AnyObject] {
                for k in kids where CFGetTypeID(k) == AXUIElementGetTypeID() {
                    queue.append(k as! AXUIElement)
                }
            }
        }

        let joined = lines.joined(separator: " | ")
        return (url, String(joined.prefix(maxChars)), fields)
    }
}
