import AppKit
import AVFoundation
@preconcurrency import ApplicationServices
import AutocompleteCore
import MacContextCapture
import PrefillBridge

@MainActor
final class Controller {
    let overlay = Overlay()
    let fieldControl = AppFieldControl()
    let suggester = Suggester()
    let keyTap = KeyTap()
    let stream = StreamWatcher()

    private lazy var prewarmer = Prewarmer(suggester: suggester, stream: stream, fieldControl: fieldControl)
    private var prewarmCache: PrewarmCache { prewarmer.cache }
    private let inserter = Inserter()
    private let reader = FocusedFieldReader()
    private let tracker = AccessibilityContextTracker()

    var enabled = true {
        didSet {
            if !enabled {
                reset()
            } else {
                tracker.requestRefresh()
            }
        }
    }
    var onStatus: ((String) -> Void)?

    private var focusedElement: AXUIElement?
    private var lastSnapshot: FocusedFieldSnapshot?
    private var lastContext: FieldContext?
    private var lastValue: String?
    private var lastAllowsLearning = false
    private var session = SuggestionSession()
    private var config = SettingsStore.shared.current
    private var suggestTask: Task<Void, Never>?
    private var debounce: DispatchWorkItem?
    private var pasteDebounce: DispatchWorkItem?
    private var scrollCheck: DispatchWorkItem?
    private var preparedPids = Set<pid_t>()
    private var permissionTimer: Timer?
    private var appActivationObserver: NSObjectProtocol?
    private var trackerStarted = false
    private var sampledColorCache: [String: (color: SampledFieldColor, ts: Date)] = [:]
    private let work = DispatchQueue(label: "prefill.work", qos: .userInitiated)
    private(set) var status = "" { didSet { if status != oldValue { onStatus?(status) } } }

    private(set) var isPaused = false
    var onPauseChange: (() -> Void)?
    private var resumeTimer: Timer?
    private var enabledBeforePause = true

    func start() {
        isPaused = PauseState.isActive
        applyConfig(SettingsStore.shared.current)

        stream.onAudioStatus = { [weak self] msg in
            if let msg { self?.status = msg }
        }
        stream.onPageSnapshot = { [weak self] page in
            guard let self, self.enabled, !self.session.typedInField, !self.overlay.isVisible else { return }
            self.prewarmer.pageChanged(page, config: self.config)
        }
        if !isPaused { stream.start() }

        overlay.setAppControl(fieldControl.controlView)
        fieldControl.onMenuClosed = { [weak self] in self?.tracker.requestRefresh() }
        fieldControl.onChange = { [weak self] in
            guard let self else { return }
            self.send(.appSettingChanged)
            if let snapshot = self.lastSnapshot {
                self.handleSnapshot(snapshot)
                if !self.fieldControl.isPaused(snapshot.context.target.bundleIdentifier) {
                    self.schedule(after: SuggestionSession.settingChangeDelay)
                }
            }
            self.tracker.requestRefresh()
        }
        overlay.onAcceptAtIndex = { [weak self] idx in
            self?.accept(at: idx)
        }

        keyTap.keyHandler = { [weak self] e in
            MainActor.assumeIsolated {
                self?.handleKeyDown(e) ?? false
            }
        }
        keyTap.navigationHandler = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.fieldControl.isInteracting else { return }
                self.send(.navigation)
            }
        }
        keyTap.scrollHandler = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.fieldControl.isInteracting, self.overlay.isVisible else { return }
                self.scheduleScrollGeometryCheck()
            }
        }
        keyTap.mouseDownHandler = { [weak self] location in
            MainActor.assumeIsolated {
                guard let self, !self.fieldControl.isInteracting else { return }
                if self.overlay.isVisible {
                    if self.overlay.frame.contains(location) { return }
                    self.send(.outsideClick(overlayVisible: true))
                    return
                }
                // Clicking back into an already-focused empty field (e.g. Electron Slack/Won Code where clicking
                // non-focusable message text dismissed the overlay without moving AX focus) should re-trigger suggestions.
                if self.enabled, self.suggestTask == nil, self.session.mayFetch,
                   let fieldRect = self.lastContext?.containerCocoaRect ?? self.lastContext?.fieldCocoaRect ?? self.lastSnapshot?.context.geometry.fieldRect,
                   fieldRect.insetBy(dx: -6, dy: -6).contains(location) {
                    self.send(.refocusedEmptyField)
                    return
                }
                self.send(.outsideClick(overlayVisible: false))
            }
        }
        keyTap.mouseMovedHandler = { [weak self] location in
            Task { @MainActor [weak self] in
                guard let self, self.enabled, !self.overlay.isVisible else { return }
                self.prewarmer.pointerMoved(to: location, config: self.config)
            }
        }

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.fieldControl.isInteracting else { return }
                self.reset()
                self.tracker.requestRefresh()
            }
        }

        tracker.addListener { [weak self] snapshot in
            self?.handleSnapshot(snapshot)
        }
        checkPermissions()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkPermissions()
            }
        }
        if let permissionTimer {
            RunLoop.main.add(permissionTimer, forMode: .common)
        }
    }

    /// Stops everything: suggestions, the keyboard tap, focus tracking, the live stream,
    /// the mic, and learning. Persists across relaunch until `until` (nil = until resumed).
    func pause(until: Date?) {
        PauseState.until = until ?? .distantFuture
        if !isPaused || enabled { enabledBeforePause = enabled }
        isPaused = true
        enabled = false
        keyTap.stop()
        if trackerStarted {
            tracker.stop()
            trackerStarted = false
        }
        stream.stop()
        status = ""
        scheduleAutoResume()
        Log.write("paused until \(until.map { "\($0)" } ?? "resumed")")
        onPauseChange?()
    }

    func resume() {
        PauseState.until = nil
        resumeTimer?.invalidate()
        resumeTimer = nil
        guard isPaused else { return }
        isPaused = false
        enabled = enabledBeforePause
        applyConfig(SettingsStore.shared.current)
        stream.start()
        checkPermissions()
        Log.write("resumed")
        onPauseChange?()
    }

    private func scheduleAutoResume() {
        resumeTimer?.invalidate()
        resumeTimer = nil
        guard let until = PauseState.until, until != .distantFuture else { return }
        let t = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.resume() }
        }
        RunLoop.main.add(t, forMode: .common)
        resumeTimer = t
    }

    /// Re-applies a persisted pause after launch.
    func restorePause() {
        guard isPaused else { return }
        pause(until: PauseState.until == .distantFuture ? nil : PauseState.until)
    }

    func applyConfig(_ cfg: Config) {
        config = cfg
        guard !isPaused else { return }
        stream.onAir = cfg.liveStream
        stream.studioMicEnabled = cfg.studioMic
        if !cfg.prewarm {
            prewarmCache.clear()
        }
    }

    private func checkPermissions() {
        guard enabled, !isPaused else { return }
        guard AXIsProcessTrusted() else {
            status = "Grant Accessibility access to Prefill in System Settings → Privacy & Security"
            return
        }
        if !trackerStarted {
            trackerStarted = true
            tracker.start()
        }
        guard keyTap.start() else {
            status = "Accessibility event tap unavailable — toggle Prefill in Privacy & Security → Accessibility"
            return
        }
        if status.hasPrefix("Grant Accessibility") || status.hasPrefix("Accessibility") { status = "" }
        guard status == StudioAudio.micDenied else { return }
        if !config.studioMic || !config.liveStream {
            status = ""
        } else if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            status = ""
            stream.syncStudioAudio()
        }
    }

    // MARK: Keys

    private func handleKeyDown(_ e: CGEvent) -> Bool {
        if fieldControl.isInteracting { return false }
        let code = e.getIntegerValueField(.keyboardEventKeycode)
        let flags = e.flags
        let mods = flags.intersection([.maskCommand, .maskControl, .maskAlternate])

        if overlay.isVisible {
            let fieldIsEmpty = (lastContext?.textBefore ?? lastSnapshot?.context.beforeCursor ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let action = KeybindingPolicy.resolve(
                keyCode: code,
                shift: flags.contains(.maskShift),
                hasModifiers: !mods.isEmpty,
                mode: config.acceptMode,
                fieldIsEmpty: fieldIsEmpty,
                atEndOfLine: lastSnapshot?.context.geometry.isAtEndOfLine ?? true,
                onBlankTrailingLine: session.newLineArmed && NewLineTrigger.isEligible(
                    before: lastContext?.textBefore ?? "",
                    after: lastContext?.textAfter ?? "",
                    isSingleLine: lastContext?.isSingleLine ?? true
                )
            )
            switch action {
            case .next: overlay.next(); return true
            case .prev: overlay.prev(); return true
            case .accept: accept(at: overlay.index, viaSpace: code == KeybindingPolicy.keySpace); return true
            case .dismiss: send(.overlayKey(.dismiss)); return true
            case .passThrough: send(.overlayKey(.passThrough))
            }
        }

        // ⌘V of an Arrowclip recording or a screenshot: let the paste through.
        if code == 9, flags.contains(.maskCommand), !flags.contains(.maskAlternate), !flags.contains(.maskControl) {
            if ArrowclipRecordings.pasteboardHoldsRecording() {
                send(.pasteIntercepted)
                stream.ingestArrowclipRecordings()
                return false
            }
            if Self.pasteboardHasImageOnly() {
                send(.pasteIntercepted)
                scheduleImagePasteSuggestion()
                return false
            }
        }

        if (code == 36 || code == 76) && mods.isEmpty {
            if let v = focusedElement?.value, !v.isEmpty { lastValue = v }
            send(.returnKey)
        } else if code == 53 {
            send(.escapeKey)
        } else {
            send(.otherKey(hasModifiers: !mods.isEmpty))
        }
        return false
    }

    private func accept(at idx: Int, viaSpace: Bool = false) {
        guard overlay.suggestions.indices.contains(idx),
              !fieldControl.isPaused(lastContext?.bundleID ?? "") else { return }
        let ctx = lastContext
        let allowsLearning = lastAllowsLearning
        let text = FieldClassifier.sanitize(overlay.suggestions[idx], isSingleLine: ctx?.isSingleLine ?? false)
        send(.accepted(index: idx, inserted: !text.isEmpty))
        guard !text.isEmpty else { return }

        let insertText = FieldClassifier.textForAcceptance(
            text,
            viaSpace: viaSpace,
            inBrowserChrome: ctx?.inBrowserChrome ?? false,
            descriptors: ctx?.descriptors ?? [:]
        )
        inserter.insert(insertText, context: ctx?.rawContext, excludedApps: config.excludedApps)
        if let ctx, allowsLearning {
            Memory.record(Accepted(ts: Date(), app: ctx.bundleID, field: ctx.label.isEmpty ? ctx.role : ctx.label, text: text))
        }
    }

    // MARK: Session effects

    private func send(_ event: SessionEvent) {
        for effect in session.handle(event) {
            switch effect {
            case .cancelPending:
                debounce?.cancel()
                pasteDebounce?.cancel()
                scrollCheck?.cancel()
                suggestTask?.cancel()
                suggestTask = nil
                overlay.hide()
            case .schedule(let delay):
                schedule(after: delay)
            case .commitFieldText(let learn, let accepted):
                remember(learn: learn, accepted: accepted)
            case .invalidatePrewarmWindow:
                if let ctx = lastContext {
                    prewarmCache.invalidateWindow(bundleID: ctx.bundleID, windowTitle: ctx.windowTitle)
                }
            case .record(let kind, let shown, let acceptedIndex):
                TelemetryStore.record(TelemetryEvent(
                    kind: kind,
                    source: shown.source,
                    route: shown.route,
                    bundleID: shown.bundleID,
                    latencyMs: shown.latencyMs,
                    suggestionCount: shown.count,
                    acceptedIndex: acceptedIndex
                ))
            }
        }
    }

    private func reset() {
        send(.leftField)
        focusedElement = nil
        lastSnapshot = nil
        lastContext = nil
        lastAllowsLearning = false
    }

    /// Hands what was typed in the field being left to the brain.
    private func remember(learn: Bool, accepted: Bool) {
        defer { lastValue = nil }
        guard learn, lastAllowsLearning, let v = lastValue, v.count <= 3000, config.learn else { return }
        let c = lastContext
        let appName = c?.appName ?? lastSnapshot?.context.target.appName ?? ""
        let windowTitle = c?.windowTitle ?? lastSnapshot?.context.target.windowTitle ?? ""
        let fieldName = c.map { $0.label.isEmpty ? $0.role : $0.label }
            ?? lastSnapshot?.context.labels.first
            ?? lastSnapshot?.context.placeholder
            ?? ""
        Brain.observe(Observation(ts: Date(), app: appName, window: windowTitle, url: c?.pageURL, field: fieldName, text: v, accepted: accepted))
    }

    // MARK: ⌘V Image Paste Trigger

    private static func pasteboardHasImageOnly() -> Bool {
        let pb = NSPasteboard.general
        if let str = pb.string(forType: .string), !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil
    }

    private static func clipboardImageData() -> Data? {
        let pb = NSPasteboard.general
        return pb.data(forType: .png) ?? pb.data(forType: .tiff)
    }

    private func scheduleImagePasteSuggestion() {
        pasteDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.handleImagePaste()
        }
        pasteDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: item)
    }

    private func handleImagePaste() {
        guard enabled else { return }
        let frontApp = NSWorkspace.shared.frontmostApplication
        let isSandboxWindow = frontApp?.processIdentifier == getpid() && (NSApp.keyWindow?.title == "Welcome to Prefill")
        if frontApp?.processIdentifier == getpid(), !isSandboxWindow { return }

        let resolved = reader.focusedSnapshotAndElement()
        guard let liveSnapshot = resolved?.snapshot ?? lastSnapshot else { return }
        let liveElement = resolved?.element ?? focusedElement
        guard isActivelyFocused(liveElement) else { return }

        let decision = PrefillCompatibility.decision(for: liveSnapshot.context, excludedApps: config.excludedApps)
        guard decision.shouldSuggest, !fieldControl.isPaused(liveSnapshot.context.target.bundleIdentifier) else { return }

        var baseCtx = ContextBuilder.buildBase(snapshot: liveSnapshot, element: liveElement, pid: frontApp?.processIdentifier)
        // Only suggest alongside an attached image when the text box itself is still empty.
        let fieldIsEmpty = baseCtx.textBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && baseCtx.textAfter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard fieldIsEmpty, let anchor = baseCtx.anchorCocoaRect,
              let rawImageData = Self.clipboardImageData() else { return }

        focusedElement = liveElement
        lastSnapshot = liveSnapshot
        lastContext = baseCtx
        lastAllowsLearning = decision.allowsLearning
        send(.imagePasteFocused)
        let gen = session.beginRequest()

        baseCtx.recentStream = stream.recentContext(maxChars: 2500)
        let ctx = baseCtx
        let config = self.config
        suggestTask = Task { [weak self, suggester] in
            let prepared = await Task.detached(priority: .userInitiated) {
                VisionImageProcessor.prepareClipboardImage(rawImageData, maxDimension: 1024)
            }.value
            guard let prepared, let self, self.session.isCurrent(gen) else { return }
            let key = PrewarmKey.vision(imageHash: prepared.hash)
            if let cached = self.prewarmCache.lookup(key: key) {
                let outcome = SuggestOutcome(suggestions: cached.suggestions, source: "vision", route: "vision_paste", latencyMs: 1)
                self.presentOutcome(outcome, ctx: ctx, anchorCocoa: anchor)
                return
            }
            var visionCtx = ctx
            visionCtx.attachedImageJPEG = prepared.jpeg
            guard let result = await suggester.suggest(visionCtx, mode: .interactive, config: config),
                  self.session.isCurrent(gen) else { return }
            if case .success(let outcome) = result, !outcome.suggestions.isEmpty {
                self.prewarmCache.store(key: key, suggestions: outcome.suggestions, source: "vision", screenText: prepared.hash)
            }
            self.handleSuggestResult(result, ctx: visionCtx, anchorCocoa: anchor)
        }
    }

    // MARK: Focus tracking (push-driven via MacContextCapture.AccessibilityContextTracker)

    private func handleSnapshot(_ snapshot: FocusedFieldSnapshot?) {
        guard !fieldControl.isInteracting else { return }
        guard enabled else { return }
        if let front = NSWorkspace.shared.frontmostApplication {
            if front.processIdentifier == getpid() {
                let isSandboxWindow = front.isActive && (NSApp.keyWindow?.title == "Welcome to Prefill")
                if !isSandboxWindow {
                    if lastSnapshot != nil { reset() }
                    return
                }
            }
            prepareManualAccessibility(front)
            if let snapshot, snapshot.context.target.bundleIdentifier != front.bundleIdentifier {
                reset()
                return
            }
        }

        guard let snapshot else {
            if lastSnapshot != nil { reset() }
            return
        }

        let decision = PrefillCompatibility.decision(for: snapshot.context, excludedApps: config.excludedApps)
        guard decision.shouldSuggest else {
            if lastSnapshot != nil { reset() }
            return
        }

        let currentElement = reader.focusedTextElement()
        guard isActivelyFocused(currentElement) else {
            if lastSnapshot != nil { reset() }
            return
        }
        fieldControl.configure(bundleID: snapshot.context.target.bundleIdentifier, appName: snapshot.context.target.appName)
        if fieldControl.isPaused(snapshot.context.target.bundleIdentifier) {
            let sameField = isSameField(currentElement: currentElement, snapshot: snapshot)
            send(.appPaused(sameField: sameField))
            if !sameField { lastContext = nil }
            lastAllowsLearning = false
            lastSnapshot = snapshot
            focusedElement = currentElement
            return
        }
        let fullText = snapshot.context.beforeCursor + snapshot.context.afterCursor

        if isSameField(currentElement: currentElement, snapshot: snapshot) {
            if overlay.isVisible, let previous = lastSnapshot,
               (!PrefillCompatibility.isCurrentSuggestion(expected: previous.context, current: snapshot.context)
                || previous.context.geometry != snapshot.context.geometry) {
                send(.fieldChanged)
            }
            lastSnapshot = snapshot
            lastAllowsLearning = decision.allowsLearning
            if !fullText.isEmpty { lastValue = fullText }
            return
        }

        send(.focusedNewField)
        lastContext = nil
        focusedElement = currentElement
        lastSnapshot = snapshot
        lastAllowsLearning = decision.allowsLearning
        lastValue = fullText.isEmpty ? nil : fullText
    }

    private func isSameField(currentElement: AXUIElement?, snapshot: FocusedFieldSnapshot) -> Bool {
        if let prev = focusedElement, let curr = currentElement {
            return CFEqual(prev, curr)
                && lastSnapshot?.context.target == snapshot.context.target
                && lastSnapshot?.context.labels == snapshot.context.labels
                && lastSnapshot?.context.placeholder == snapshot.context.placeholder
        }
        guard let prevSnap = lastSnapshot else { return false }
        return prevSnap.context.target == snapshot.context.target
            && prevSnap.context.labels == snapshot.context.labels
            && prevSnap.context.placeholder == snapshot.context.placeholder
    }

    /// Confirms the user actually clicked/focused this text element (blocks unfocused DOM inputs
    /// when a browser reports `AXWebArea` as the focused element).
    private func isActivelyFocused(_ element: AXUIElement?) -> Bool {
        guard let element else { return false }
        var node: AXUIElement? = element
        var sawExplicitFalse = false
        for _ in 0..<3 {
            guard let n = node else { break }
            if let focused = n.raw(kAXFocusedAttribute) as? Bool {
                if focused { return true }
                sawExplicitFalse = true
            } else if let num = n.raw(kAXFocusedAttribute) as? NSNumber {
                if num.boolValue { return true }
                sawExplicitFalse = true
            }
            node = n.parent
        }
        if sawExplicitFalse { return false }
        let system = AXUIElementCreateSystemWide()
        if let direct = system.element(kAXFocusedUIElementAttribute) {
            return CFEqual(direct, element)
        }
        return false
    }

    private func prepareManualAccessibility(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard !preparedPids.contains(pid) else { return }
        preparedPids.insert(pid)
        let el = AXUIElementCreateApplication(pid)
        el.set("AXManualAccessibility", kCFBooleanTrue)
    }

    // MARK: Suggestions

    private func schedule(after delay: TimeInterval) {
        debounce?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.fetch() }
        debounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Only dismisses the overlay on scroll if the focused field itself actually moved on screen
    /// (e.g. a scrolling webpage form). Scrolling Slack's sidebar or chat history keeps a pinned composer visible.
    private func scheduleScrollGeometryCheck() {
        scrollCheck?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.overlay.isVisible else { return }
            guard let expectedFrame = self.lastContext?.fieldAXRect,
                  let element = self.focusedElement,
                  self.isActivelyFocused(element),
                  let currentFrame = element.frame else {
                self.send(.fieldChanged)
                return
            }
            let moved = abs(expectedFrame.minX - currentFrame.minX) >= 2
                || abs(expectedFrame.minY - currentFrame.minY) >= 2
                || abs(expectedFrame.width - currentFrame.width) >= 2
                || abs(expectedFrame.height - currentFrame.height) >= 2
            if moved {
                self.send(.fieldChanged)
            }
        }
        scrollCheck = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: item)
    }

    private func fetch() {
        guard enabled, session.mayFetch else { return }
        let frontApp = NSWorkspace.shared.frontmostApplication
        let isSandboxWindow = frontApp?.processIdentifier == getpid() && (NSApp.keyWindow?.title == "Welcome to Prefill")
        if frontApp?.processIdentifier == getpid(), !isSandboxWindow { return }

        let resolved = reader.focusedSnapshotAndElement()
        if session.newLineArmed && resolved == nil { return }
        guard let liveSnapshot = resolved?.snapshot ?? lastSnapshot else { return }
        let liveElement = resolved != nil ? resolved?.element : focusedElement
        guard isActivelyFocused(liveElement) else { return }

        let decision = PrefillCompatibility.decision(for: liveSnapshot.context, excludedApps: config.excludedApps)
        guard decision.shouldSuggest, !fieldControl.isPaused(liveSnapshot.context.target.bundleIdentifier) else { return }

        focusedElement = liveElement
        lastSnapshot = liveSnapshot
        lastAllowsLearning = decision.allowsLearning

        var baseCtx = ContextBuilder.buildBase(snapshot: liveSnapshot, element: liveElement, pid: frontApp?.processIdentifier)
        // Existing text is eligible only after Return leaves a blank trailing line.
        let fieldIsEmpty = baseCtx.textBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && baseCtx.textAfter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let onBlankLine = NewLineTrigger.isEligible(before: baseCtx.textBefore, after: baseCtx.textAfter, isSingleLine: baseCtx.isSingleLine)
        guard session.allowsSuggestion(fieldIsEmpty: fieldIsEmpty, onBlankTrailingLine: onBlankLine) else { return }

        let gen = session.beginRequest()
        baseCtx.recentStream = stream.recentContext(maxChars: 4000)
        lastContext = baseCtx

        let allLabels = liveSnapshot.context.labels + Array(baseCtx.descriptors.values)
        let fieldKey = PrewarmKey.canonicalFieldKey(
            role: baseCtx.role, subrole: baseCtx.subrole, labels: allLabels,
            placeholder: liveSnapshot.context.placeholder, inBrowserChrome: baseCtx.inBrowserChrome
        )
        let isReplyBox = FieldClassifier.isReplyComposeField(
            role: baseCtx.role, subrole: baseCtx.subrole, labels: allLabels,
            placeholder: liveSnapshot.context.placeholder, inBrowserChrome: baseCtx.inBrowserChrome
        )
        let candidateKeys = PrewarmCache.candidateKeys(
            bundleID: baseCtx.bundleID, windowTitle: baseCtx.windowTitle, fieldKey: fieldKey, isReplyBox: isReplyBox
        )
        let usePrewarm = fieldIsEmpty && config.prewarm

        // A finished prewarm answers instantly.
        if usePrewarm, let cached = prewarmCache.lookupFirst(keys: candidateKeys), let rect = baseCtx.anchorCocoaRect {
            presentOutcome(SuggestOutcome(suggestions: cached.suggestions, source: cached.source, route: fieldKey, latencyMs: 1), ctx: baseCtx, anchorCocoa: rect)
            return
        }

        let ctx = baseCtx
        let inFlight = usePrewarm && ctx.anchorCocoaRect != nil ? prewarmCache.firstInFlightKey(in: candidateKeys) : nil
        suggestTask = Task { [weak self] in
            // A prewarm already in flight for this field is joined rather than duplicated.
            if let inFlight, let rect = ctx.anchorCocoaRect {
                let waitStart = Date()
                let entry = await self?.prewarmCache.awaitInFlight(key: inFlight)
                guard let self, self.session.isCurrent(gen) else { return }
                if let entry, !entry.suggestions.isEmpty {
                    let ms = max(1, Int(Date().timeIntervalSince(waitStart) * 1000))
                    self.presentOutcome(SuggestOutcome(suggestions: entry.suggestions, source: entry.source, route: fieldKey, latencyMs: ms), ctx: ctx, anchorCocoa: rect)
                    return
                }
            }
            await self?.runInteractiveFetch(baseCtx: ctx, liveElement: liveElement, gen: gen)
        }
    }

    private func runInteractiveFetch(baseCtx: FieldContext, liveElement: AXUIElement?, gen: Int) async {
        let ctx: FieldContext
        // Fresh page text from the stream (<6s old) skips the slow AX/OCR walk.
        if let page = stream.latestPage,
           page.bundleID == baseCtx.bundleID,
           page.windowTitle == baseCtx.windowTitle,
           Date().timeIntervalSince(page.capturedAt) <= 6.0,
           page.text.count >= 40,
           !baseCtx.inBrowserChrome {
            var fast = baseCtx
            fast.screenBefore = page.text
            if fast.pageURL == nil { fast.pageURL = page.url }
            ctx = fast
        } else {
            let axEnriched = await enrichScreenTextOffMain(baseCtx, element: liveElement)
            ctx = await ContextBuilder.enrichWithOCRIfAvailable(axEnriched)
        }
        guard session.isCurrent(gen) else { return }
        lastContext = ctx
        var presentedStreamed = false
        let anchor = ctx.anchorCocoaRect
        let result = await suggester.suggest(ctx, mode: .interactive, config: config) { [weak self] partial in
            await MainActor.run { [weak self] in
                guard let self, self.session.isCurrent(gen), let anchor, !partial.suggestions.isEmpty else { return }
                if !presentedStreamed {
                    presentedStreamed = true
                    self.clearSuggestionStatus()
                    self.presentOutcome(partial, ctx: ctx, anchorCocoa: anchor)
                } else if self.overlay.isVisible {
                    self.overlay.updateSuggestions(partial.suggestions)
                }
            }
        }
        guard let result, session.isCurrent(gen) else { return }
        if presentedStreamed {
            if case .success(let outcome) = result, !outcome.suggestions.isEmpty, overlay.isVisible {
                overlay.updateSuggestions(outcome.suggestions)
            }
            return
        }
        handleSuggestResult(result, ctx: ctx, anchorCocoa: anchor)
    }

    private func enrichScreenTextOffMain(_ ctx: FieldContext, element: AXUIElement?) async -> FieldContext {
        await withCheckedContinuation { cont in
            work.async { cont.resume(returning: ContextBuilder.enrichScreenText(ctx, element: element)) }
        }
    }

    /// A working suggestion says nothing about the microphone, so that warning stays.
    private func clearSuggestionStatus() {
        if status != StudioAudio.micDenied { status = "" }
    }

    private func handleSuggestResult(_ result: Result<SuggestOutcome, SuggestError>, ctx: FieldContext, anchorCocoa: CGRect?) {
        switch result {
        case .success(let outcome):
            clearSuggestionStatus()
            if let rect = anchorCocoa, !outcome.suggestions.isEmpty {
                presentOutcome(outcome, ctx: ctx, anchorCocoa: rect)
            }
        case .failure(let e):
            status = e.description
        }
    }

    private func canPresentSuggestion(for ctx: FieldContext) -> Bool {
        guard enabled, !fieldControl.isInteracting, !fieldControl.isPaused(ctx.bundleID),
              let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == ctx.pid,
              let live = reader.focusedSnapshotAndElement(),
              isActivelyFocused(live.element),
              let expectedElement = focusedElement,
              CFEqual(expectedElement, live.element),
              PrefillCompatibility.isCurrentSuggestion(expected: ctx.rawContext, current: live.snapshot.context) else { return false }
        if let expectedFrame = ctx.fieldAXRect, let currentFrame = live.element.frame {
            guard abs(expectedFrame.minX - currentFrame.minX) < 2,
                  abs(expectedFrame.minY - currentFrame.minY) < 2,
                  abs(expectedFrame.width - currentFrame.width) < 2,
                  abs(expectedFrame.height - currentFrame.height) < 2 else { return false }
        }
        return true
    }

    private func presentOutcome(_ outcome: SuggestOutcome, ctx: FieldContext, anchorCocoa: CGRect) {
        guard canPresentSuggestion(for: ctx) else { return }
        fieldControl.configure(bundleID: ctx.bundleID, appName: ctx.appName)
        send(.presented(ShownSuggestion(
            source: outcome.source,
            route: outcome.route,
            bundleID: ctx.bundleID,
            latencyMs: outcome.latencyMs,
            count: outcome.suggestions.count
        )))
        let fieldIsEmpty = ctx.textBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let latency = LatencyLabel.text(source: outcome.source, latencyMs: outcome.latencyMs)
        let hint = KeybindingPolicy.hintText(mode: config.acceptMode, fieldIsEmpty: fieldIsEmpty)

        let useTakeover = config.presentationMode == .ghost
            && ctx.textAfter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if useTakeover {
            let containerRect = ctx.containerCocoaRect ?? ctx.fieldCocoaRect ?? anchorCocoa
            let colorCacheKey = "\(ctx.bundleID)|\(ctx.windowTitle)"
            let resolvedColor: SampledFieldColor? = {
                if let existing = ctx.sampledBackground { return existing }
                if let cached = sampledColorCache[colorCacheKey], Date().timeIntervalSince(cached.ts) < 30 {
                    return cached.color
                }
                return nil
            }()

            // Pre-sample exact field RGB (~12-18ms) before fading in so the takeover container matches
            // the host app's light/dark theme seamlessly from frame 1 (zero flash).
            if fieldIsEmpty, resolvedColor == nil, let pid = ctx.pid, let axFrame = ctx.fieldAXRect, CGPreflightScreenCaptureAccess() {
                let expectedGen = session.generation
                Task { [weak self] in
                    let sampled = await ContextBuilder.sampleFieldBackground(pid: pid, axFieldFrame: axFrame)
                    await MainActor.run { [weak self] in
                        guard let self, self.session.isCurrent(expectedGen), self.canPresentSuggestion(for: ctx) else { return }
                        if let sampled {
                            self.sampledColorCache[colorCacheKey] = (sampled, Date())
                        }
                        self.overlay.showTakeover(
                            outcome.suggestions,
                            caretCocoa: anchorCocoa,
                            containerCocoa: containerRect,
                            isSingleLine: ctx.isSingleLine,
                            sampledBackground: sampled,
                            source: outcome.source,
                            latency: latency,
                            hint: hint
                        )
                    }
                }
            } else {
                if let c = resolvedColor {
                    sampledColorCache[colorCacheKey] = (c, Date())
                }
                overlay.showTakeover(
                    outcome.suggestions,
                    caretCocoa: anchorCocoa,
                    containerCocoa: containerRect,
                    isSingleLine: ctx.isSingleLine,
                    sampledBackground: resolvedColor,
                    source: outcome.source,
                    latency: latency,
                    hint: hint
                )
            }
        } else {
            overlay.showCard(outcome.suggestions, anchorCocoa: anchorCocoa, sampledBackground: ctx.sampledBackground, source: outcome.source, latency: latency, hint: hint)
        }

        TelemetryStore.record(TelemetryEvent(
            kind: .shown,
            source: outcome.source,
            route: outcome.route,
            bundleID: ctx.bundleID,
            latencyMs: outcome.latencyMs,
            suggestionCount: outcome.suggestions.count
        ))
    }
}
