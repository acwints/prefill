import AppKit
import ApplicationServices
import AutocompleteCore
import PrefillBridge
import TextInsertion

/// Global keyboard event tap (active tap under Accessibility — no Input Monitoring prompt needed)
/// plus an AppKit global mouse monitor for dismissing on clicks outside the overlay.
final class KeyTap {
    var keyHandler: ((CGEvent) -> Bool)?
    var navigationHandler: (() -> Void)?
    var scrollHandler: (() -> Void)?
    var mouseDownHandler: ((NSPoint) -> Void)?
    var mouseMovedHandler: ((NSPoint) -> Void)?
    private(set) var tap: CFMachPort?
    private var mouseMoveMonitor: Any?
    private var runLoopSource: CFRunLoopSource?
    private var lastMouseMoveSent: CFAbsoluteTime = 0

    @discardableResult
    func start() -> Bool {
        installMouseMonitorIfNeeded()
        if tap != nil { return true }
        let mask: CGEventMask = [CGEventType.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .scrollWheel].reduce(0) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<KeyTap>.fromOpaque(refcon!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            if event.getIntegerValueField(.eventSourceUserData) == SynthesizedEventMarker.userData {
                return Unmanaged.passUnretained(event)
            }
            if type == .flagsChanged, !event.flags.intersection([.maskCommand, .maskControl]).isEmpty {
                me.navigationHandler?()
            }
            if type == .scrollWheel { me.scrollHandler?() }
            if type == .leftMouseDown || type == .rightMouseDown {
                let top = NSScreen.screens.first?.frame.maxY ?? 0
                me.mouseDownHandler?(NSPoint(x: event.location.x, y: top - event.location.y))
            }
            if type == .keyDown, me.keyHandler?(event) == true { return nil }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        tap = t
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        runLoopSource = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    /// Removes the event tap and mouse monitor so Prefill sees no input at all.
    func stop() {
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false)
            if let src = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
            CFMachPortInvalidate(t)
        }
        tap = nil
        runLoopSource = nil
        if let m = mouseMoveMonitor { NSEvent.removeMonitor(m) }
        mouseMoveMonitor = nil
    }

    private func installMouseMonitorIfNeeded() {
        if mouseMoveMonitor == nil {
            mouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
                guard let self else { return }
                let now = CFAbsoluteTimeGetCurrent()
                guard now - self.lastMouseMoveSent >= 0.12 else { return }
                self.lastMouseMoveSent = now
                self.mouseMovedHandler?(NSEvent.mouseLocation)
            }
        }
    }
}

/// Uses `.privateState` event source (so physical keys like Return/Space being released never pollute
/// synthesized events), gives `pboard` 35ms to commit before pasting, and paces Unicode chunks slightly
/// so Chrome/Electron inputs never drop characters.
private final class SafeKeystrokeSynthesizer: KeystrokeSynthesizing {
    private static let keyV: CGKeyCode = 9
    private static let keyDelete: CGKeyCode = 51

    private func makeSource() -> CGEventSource? {
        let src = CGEventSource(stateID: .privateState)
        src?.userData = SynthesizedEventMarker.userData
        return src
    }

    func paste() {
        usleep(35_000) // Let pboard commit the new clipboard contents before ⌘V arrives.
        sendShortcut(Self.keyV, flags: .maskCommand)
    }

    func pasteAndMatchStyle() {
        usleep(35_000)
        sendShortcut(Self.keyV, flags: [.maskCommand, .maskAlternate, .maskShift])
    }

    func deleteBackward() {
        sendShortcut(Self.keyDelete, flags: [])
    }

    func selectTextRange(location: Int, length: Int) -> Bool {
        let system = AXUIElementCreateSystemWide()
        guard let field = system.element(kAXFocusedUIElementAttribute) else { return false }
        var range = CFRange(location: location, length: length)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func type(_ string: String) {
        guard !string.isEmpty else { return }
        let src = makeSource()
        var utf16 = Array(string.utf16)
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: keyDown) else { continue }
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: SynthesizedEventMarker.userData)
            event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
            event.post(tap: .cgSessionEventTap)
        }
        usleep(4_000)
    }

    private func sendShortcut(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        let src = makeSource()
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: keyDown) else { continue }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: SynthesizedEventMarker.userData)
            event.post(tap: .cgSessionEventTap)
        }
    }
}

/// Inserts accepted suggestions via direct Unicode injection (short single-line strings, zero clipboard touch)
/// or transient pasteboard paste with 800ms restore safety for long/multi-line replies.
final class Inserter {
    private let engine = PasteboardCompletionInserter(
        synthesizer: SafeKeystrokeSynthesizer(),
        pasteboard: TransientSystemPasteboard(),
        restoreDelayNanoseconds: 800_000_000
    )

    private let directSynthesizer = SafeKeystrokeSynthesizer()

    /// Types text directly via Unicode CGEvents without ever touching `NSPasteboard` — safe to run
    /// right after the user presses `⌘V` to paste a recorded `.mp4` file so we never race with the
    /// host app reading the video off the clipboard.
    func typeDirectly(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        Task.detached(priority: .userInitiated) { [directSynthesizer] in
            var idx = cleaned.startIndex
            while idx < cleaned.endIndex {
                let end = cleaned.index(idx, offsetBy: 16, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
                directSynthesizer.type(String(cleaned[idx..<end]))
                idx = end
            }
        }
    }

    func insert(_ text: String, context: TextFieldContext?, excludedApps: [String]) {
        let plan: InsertionPlan
        if let context {
            plan = PrefillCompatibility.insertionPlan(for: text, context: context, excludedApps: excludedApps)
        } else {
            let strategy: InsertionStrategy = (!text.contains("\n") && text.count <= 120)
                ? .chunkedStringInjection(size: 8)
                : .pasteboardPaste
            plan = InsertionPlan(text: text, strategy: strategy, restorePasteboard: true)
        }
        Task.detached(priority: .userInitiated) { [engine] in
            do {
                try await engine.insert(plan: plan)
            } catch {
                Log.write("insert failed: \(error)")
            }
        }
    }
}
