import CoreGraphics
import Foundation

public struct PrewarmKey: Hashable, Sendable {
    public var bundleID: String
    public var windowTitle: String
    public var fieldKey: String

    public init(bundleID: String, windowTitle: String, fieldKey: String = "") {
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.fieldKey = fieldKey
    }

    public static func vision(imageHash: String) -> PrewarmKey {
        PrewarmKey(bundleID: "prefill.vision", windowTitle: imageHash, fieldKey: "paste")
    }

    public static func canonicalFieldKey(
        role: String?,
        subrole: String?,
        labels: [String],
        placeholder: String?,
        inBrowserChrome: Bool
    ) -> String {
        if inBrowserChrome { return "urlbar" }
        if FieldClassifier.isSearchField(role: role, subrole: subrole, labels: labels, placeholder: placeholder) {
            return "search"
        }
        if FieldClassifier.isReplyComposeField(
            role: role,
            subrole: subrole,
            labels: labels,
            placeholder: placeholder,
            inBrowserChrome: false
        ) {
            return "reply"
        }
        let raw = ([placeholder] + labels.map(Optional.some))
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .first { !$0.isEmpty } ?? (role?.lowercased() ?? "input")
        return String(raw.prefix(48))
    }
}

public struct PrewarmEntry: Equatable, Sendable {
    public var suggestions: [String]
    public var source: String
    public var screenFingerprint: String
    public var createdAt: Date

    public init(
        suggestions: [String],
        source: String,
        screenFingerprint: String,
        createdAt: Date = Date()
    ) {
        self.suggestions = suggestions
        self.source = source
        self.screenFingerprint = screenFingerprint
        self.createdAt = createdAt
    }
}

/// A visible input element discovered on the frontmost window before the user clicks into it.
public struct DiscoveredField: Equatable, Sendable {
    public var role: String
    public var subrole: String?
    public var label: String
    public var placeholder: String
    /// Frame in global Cocoa screen coordinates (origin bottom-left, matching `NSEvent.mouseLocation`).
    public var cocoaRect: CGRect
    public var isEmpty: Bool

    public init(
        role: String,
        subrole: String? = nil,
        label: String = "",
        placeholder: String = "",
        cocoaRect: CGRect,
        isEmpty: Bool = true
    ) {
        self.role = role
        self.subrole = subrole
        self.label = label
        self.placeholder = placeholder
        self.cocoaRect = cocoaRect
        self.isEmpty = isEmpty
    }

    public var fieldKey: String {
        PrewarmKey.canonicalFieldKey(
            role: role,
            subrole: subrole,
            labels: label.isEmpty ? [] : [label],
            placeholder: placeholder.isEmpty ? nil : placeholder,
            inBrowserChrome: false
        )
    }

    public var isSingleLine: Bool {
        role == "AXTextField" || role == "AXSearchField" || role == "AXComboBox" || subrole == "AXSearchField" || cocoaRect.height <= 44
    }
}

/// Pure cursor-proximity detector: checks whether the mouse has entered a generous halo around
/// a discovered empty input field so Prefill gets a 300–600ms head start before `mouseDown`.
public enum HoverProximity {
    public static func hoveredField(
        mouseCocoa: CGPoint,
        fields: [DiscoveredField],
        halo: CGFloat = 56
    ) -> DiscoveredField? {
        var best: (field: DiscoveredField, distSq: CGFloat)?
        for field in fields where field.isEmpty && field.cocoaRect.width >= 40 && field.cocoaRect.height >= 16 {
            let expanded = field.cocoaRect.insetBy(dx: -halo, dy: -halo)
            guard expanded.contains(mouseCocoa) else { continue }
            // Prefer exact hit (distance 0), otherwise closest edge/center.
            let dx: CGFloat
            if mouseCocoa.x < field.cocoaRect.minX {
                dx = field.cocoaRect.minX - mouseCocoa.x
            } else if mouseCocoa.x > field.cocoaRect.maxX {
                dx = mouseCocoa.x - field.cocoaRect.maxX
            } else {
                dx = 0
            }
            let dy: CGFloat
            if mouseCocoa.y < field.cocoaRect.minY {
                dy = field.cocoaRect.minY - mouseCocoa.y
            } else if mouseCocoa.y > field.cocoaRect.maxY {
                dy = mouseCocoa.y - field.cocoaRect.maxY
            } else {
                dy = 0
            }
            let distSq = dx * dx + dy * dy
            if best == nil || distSq < best!.distSq {
                best = (field, distSq)
            }
        }
        return best?.field
    }
}

/// Thread-safe TTL + singleflight cache of speculatively pre-drafted suggestions.
/// Supports instant ~0ms hits when finished, joining in-flight pre-warms mid-request
/// (so we never waste a head start), and a rolling per-minute speculation budget cap.
public final class PrewarmCache: @unchecked Sendable {
    private struct InFlightSlot {
        var screenFingerprint: String
        var startedAt: Date
        var waiters: [CheckedContinuation<PrewarmEntry?, Never>]
    }

    private let lock = NSLock()
    private var entries: [PrewarmKey: PrewarmEntry] = [:]
    private var inFlight: [PrewarmKey: InFlightSlot] = [:]
    private var recentSpeculations: [Date] = []
    private let ttl: TimeInterval
    private let maxEntries: Int
    private let maxSpeculationsPerMinute: Int

    public static let messagingBundleIDs: Set<String> = [
        "com.tinyspeck.slackmacgap",
        "com.apple.MobileSMS",
        "com.apple.mail",
        "com.hnc.Discord",
        "net.whatsapp.WhatsApp",
        "ru.keepcoder.Telegram",
        "com.readdle.smartemail-Mac",
        "com.superhuman.electron",
    ]

    public static let highIntentComposerBundleIDs: Set<String> = [
        "com.anthropic.claudefordesktop",
        "com.openai.chat",
        "com.linear",
        "notion.id",
        "com.t3tools.t3code",
        "com.t3.code",
        "ai.won.code",
    ]

    public static let messagingDomains: Set<String> = [
        "mail.google.com",
        "app.slack.com",
        "slack.com",
        "discord.com",
        "web.whatsapp.com",
        "messages.google.com",
        "mail.superhuman.com",
    ]

    public static let highIntentComposerDomains: Set<String> = [
        "claude.ai",
        "chatgpt.com",
        "chat.openai.com",
        "t3.chat",
        "linear.app",
        "github.com",
        "notion.so",
    ]

    public init(ttl: TimeInterval = 120, maxEntries: Int = 36, maxSpeculationsPerMinute: Int = 4) {
        self.ttl = ttl
        self.maxEntries = maxEntries
        self.maxSpeculationsPerMinute = maxSpeculationsPerMinute
    }

    public static func isPrewarmCandidate(bundleID: String, url: String?) -> Bool {
        if messagingBundleIDs.contains(bundleID) || highIntentComposerBundleIDs.contains(bundleID) {
            return true
        }
        let lowerBundle = bundleID.lowercased()
        if lowerBundle.contains("t3code") || lowerBundle.contains("t3-code") || lowerBundle.contains("won.code") {
            return true
        }
        if let host = url.flatMap({ URL(string: $0)?.host?.lowercased() }) {
            let clean = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if messagingDomains.contains(clean) || highIntentComposerDomains.contains(clean) {
                return true
            }
        }
        return false
    }

    /// Deep, testable page-level pre-warm selection policy: enforces privacy scenes, skips Apple Mail
    /// inbox-list views and active AI-working turns, blocks integrated terminals, prefers an actually discovered
    /// empty compose box, and falls back to a synthetic reply box only for known messaging surfaces.
    public static func selectFieldToPrewarm(
        bundleID: String,
        windowTitle: String,
        url: String?,
        text: String,
        fields: [DiscoveredField],
        excludedApps: [String] = []
    ) -> DiscoveredField? {
        guard isPrewarmCandidate(bundleID: bundleID, url: url) else { return nil }
        guard !text.isEmpty || !fields.isEmpty else { return nil }
        guard !StreamBuffer.isPrivateScene(
            bundleID: bundleID,
            windowTitle: windowTitle,
            url: url,
            excludedApps: excludedApps
        ) else {
            return nil
        }

        let lowerTitle = windowTitle.lowercased()
        if bundleID == "com.apple.mail",
           (lowerTitle.contains("all inboxes") || lowerTitle.hasPrefix("inbox") || windowTitle.isEmpty) {
            return nil
        }
        // Skip prewarming coding/AI agents while a turn is actively running (the reply context will be stale).
        if lowerTitle.hasPrefix("working:") || lowerTitle.hasPrefix("working ") {
            return nil
        }

        let emptyFields = fields.filter { field in
            guard field.isEmpty else { return false }
            let labels = [field.label, field.placeholder].filter { !$0.isEmpty }
            return !FieldClassifier.isIntegratedTerminal(bundleID: bundleID, labels: labels, placeholder: field.placeholder)
        }
        if let primary = emptyFields.first(where: {
            FieldClassifier.isReplyComposeField(
                role: $0.role,
                subrole: $0.subrole,
                labels: $0.label.isEmpty ? [] : [$0.label],
                placeholder: $0.placeholder.isEmpty ? nil : $0.placeholder,
                inBrowserChrome: false
            )
        }) {
            return primary
        }

        let host = url.flatMap { URL(string: $0)?.host?.lowercased() }.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
        if messagingBundleIDs.contains(bundleID) || messagingDomains.contains(host) {
            return DiscoveredField(
                role: "AXTextArea",
                subrole: nil,
                label: "Reply",
                placeholder: "",
                cocoaRect: CGRect(x: 0, y: 0, width: 400, height: 80),
                isEmpty: true
            )
        }
        return nil
    }

    /// Ordered lookup keys for a focused field: exact fieldKey first, then generic `"reply"` fallback
    /// for messaging reply composers.
    public static func candidateKeys(
        bundleID: String,
        windowTitle: String,
        fieldKey: String,
        isReplyBox: Bool
    ) -> [PrewarmKey] {
        var keys = [PrewarmKey(bundleID: bundleID, windowTitle: windowTitle, fieldKey: fieldKey)]
        if isReplyBox && fieldKey != "reply" {
            keys.append(PrewarmKey(bundleID: bundleID, windowTitle: windowTitle, fieldKey: "reply"))
        }
        return keys
    }

    public static func fingerprint(_ text: String) -> String {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .suffix(400)
        return String(normalized)
    }

    /// Checks and consumes one slot from the rolling 60-second speculation budget.
    public func consumeSpeculationBudget(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        recentSpeculations = recentSpeculations.filter { now.timeIntervalSince($0) < 60 }
        guard recentSpeculations.count < maxSpeculationsPerMinute else { return false }
        recentSpeculations.append(now)
        return true
    }

    /// Registers an in-flight pre-warm for `key`. Returns `false` if a fresh cached entry with the
    /// same fingerprint already exists or another pre-warm for `key` is already running.
    @discardableResult
    public func beginInFlight(key: PrewarmKey, screenText: String, now: Date = Date()) -> Bool {
        let fp = Self.fingerprint(screenText)
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(now: now)
        if let existing = entries[key], existing.screenFingerprint == fp {
            return false
        }
        if let slot = inFlight[key], now.timeIntervalSince(slot.startedAt) < 25 {
            return false
        }
        inFlight[key] = InFlightSlot(screenFingerprint: fp, startedAt: now, waiters: [])
        return true
    }

    /// Completes an in-flight pre-warm, caching the result (if non-empty) and waking any click waiters.
    public func completeInFlight(
        key: PrewarmKey,
        suggestions: [String]?,
        source: String,
        screenText: String,
        now: Date = Date()
    ) {
        var entry: PrewarmEntry?
        lock.lock()
        pruneLocked(now: now)
        // No slot means the window was invalidated meanwhile, for example because the user already replied.
        if inFlight[key] != nil, let suggestions, !suggestions.isEmpty {
            let created = PrewarmEntry(
                suggestions: suggestions,
                source: source,
                screenFingerprint: Self.fingerprint(screenText),
                createdAt: now
            )
            entries[key] = created
            trimCapacityLocked()
            entry = created
        }
        let waiters = inFlight.removeValue(forKey: key)?.waiters ?? []
        lock.unlock()

        for waiter in waiters {
            waiter.resume(returning: entry)
        }
    }

    public func hasInFlight(key: PrewarmKey, now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let slot = inFlight[key] else { return false }
        return now.timeIntervalSince(slot.startedAt) < 25
    }

    /// Joins an already-running pre-warm request (or returns an already-cached entry immediately).
    /// Returns `nil` if nothing is cached or in flight for `key`.
    public func awaitInFlight(key: PrewarmKey, now: Date = Date()) async -> PrewarmEntry? {
        await withCheckedContinuation { cont in
            lock.lock()
            pruneLocked(now: now)
            if let existing = entries[key] {
                lock.unlock()
                cont.resume(returning: existing)
                return
            }
            if var slot = inFlight[key], now.timeIntervalSince(slot.startedAt) < 25 {
                slot.waiters.append(cont)
                inFlight[key] = slot
                lock.unlock()
                return
            }
            lock.unlock()
            cont.resume(returning: nil)
        }
    }

    public func store(
        key: PrewarmKey,
        suggestions: [String],
        source: String,
        screenText: String,
        now: Date = Date()
    ) {
        guard !suggestions.isEmpty else { return }
        lock.lock()
        pruneLocked(now: now)
        let entry = PrewarmEntry(
            suggestions: suggestions,
            source: source,
            screenFingerprint: Self.fingerprint(screenText),
            createdAt: now
        )
        entries[key] = entry
        trimCapacityLocked()
        let waiters = inFlight.removeValue(forKey: key)?.waiters ?? []
        lock.unlock()

        for waiter in waiters {
            waiter.resume(returning: entry)
        }
    }

    public func lookup(
        key: PrewarmKey,
        now: Date = Date()
    ) -> PrewarmEntry? {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(now: now)
        return entries[key]
    }

    /// Looks up the first matching key in priority order (e.g. exact fieldKey, then generic window key).
    public func lookupFirst(keys: [PrewarmKey], now: Date = Date()) -> PrewarmEntry? {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(now: now)
        for key in keys {
            if let entry = entries[key] {
                return entry
            }
        }
        return nil
    }

    /// Returns the first key that currently has an active in-flight pre-warm.
    public func firstInFlightKey(in keys: [PrewarmKey], now: Date = Date()) -> PrewarmKey? {
        lock.lock()
        defer { lock.unlock() }
        for key in keys {
            if let slot = inFlight[key], now.timeIntervalSince(slot.startedAt) < 25 {
                return key
            }
        }
        return nil
    }

    public func invalidate(key: PrewarmKey) {
        lock.lock()
        entries.removeValue(forKey: key)
        let waiters = inFlight.removeValue(forKey: key)?.waiters ?? []
        lock.unlock()
        for w in waiters { w.resume(returning: nil) }
    }

    /// Invalidates all entries for a `(bundleID, windowTitle)` across every fieldKey (e.g. after sending a message).
    public func invalidateWindow(bundleID: String, windowTitle: String) {
        lock.lock()
        entries = entries.filter { !($0.key.bundleID == bundleID && $0.key.windowTitle == windowTitle) }
        var waiters: [CheckedContinuation<PrewarmEntry?, Never>] = []
        for (k, slot) in inFlight where k.bundleID == bundleID && k.windowTitle == windowTitle {
            waiters.append(contentsOf: slot.waiters)
            inFlight.removeValue(forKey: k)
        }
        lock.unlock()
        for w in waiters { w.resume(returning: nil) }
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        let waiters = inFlight.values.flatMap(\.waiters)
        inFlight.removeAll()
        recentSpeculations.removeAll()
        lock.unlock()
        for w in waiters { w.resume(returning: nil) }
    }

    private func pruneLocked(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.createdAt) <= ttl }
    }

    private func trimCapacityLocked() {
        while entries.count > maxEntries {
            guard let oldest = entries.min(by: { $0.value.createdAt < $1.value.createdAt })?.key else { break }
            entries.removeValue(forKey: oldest)
        }
    }
}
