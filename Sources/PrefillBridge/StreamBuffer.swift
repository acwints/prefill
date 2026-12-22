import AppCompatibility
import AutocompleteCore
import Foundation

public enum StreamEventKind: String, Codable, Equatable, Sendable {
    case windowFocus
    case screenChange
    case speech
    case scrawlCapture
    /// A screen recording made in the companion app Arrowclip.
    case recording
}

public struct StreamEvent: Codable, Equatable, Sendable {
    public var ts: Date
    public var kind: StreamEventKind
    public var app: String
    public var bundleID: String
    public var windowTitle: String
    public var url: String?
    public var text: String

    public init(
        ts: Date = Date(),
        kind: StreamEventKind,
        app: String,
        bundleID: String,
        windowTitle: String = "",
        url: String? = nil,
        text: String = ""
    ) {
        self.ts = ts
        self.kind = kind
        self.app = app
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.url = url
        self.text = text
    }
}

/// Thread-safe rolling working memory for Prefill's "1-viewer livestream".
///
/// Automatically enforces privacy blackouts (password managers, user-excluded apps, private/incognito
/// windows, sensitive terms) before an event ever enters the buffer.
public final class StreamBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [StreamEvent] = []
    private let retentionSeconds: TimeInterval
    private let maxEvents: Int
    private let maxTextPerEvent: Int

    private static let privateWindowMarkers = [
        "private browsing",
        "incognito",
        "inprivate",
        "private window",
    ]

    public init(
        retentionSeconds: TimeInterval = 1800,
        maxEvents: Int = 120,
        maxTextPerEvent: Int = 800
    ) {
        self.retentionSeconds = retentionSeconds
        self.maxEvents = maxEvents
        self.maxTextPerEvent = maxTextPerEvent
    }

    /// Returns `true` if the given app/window/URL should be blacked out (privacy scene).
    public static func isPrivateScene(
        bundleID: String,
        windowTitle: String = "",
        url: String? = nil,
        excludedApps: [String] = []
    ) -> Bool {
        if excludedApps.contains(bundleID) {
            return true
        }
        let lowerTitle = windowTitle.lowercased()
        if privateWindowMarkers.contains(where: { lowerTitle.contains($0) }) {
            return true
        }
        let domain = url.flatMap { URL(string: $0)?.host }
        let target = AppTarget(bundleIdentifier: bundleID, appName: "", windowTitle: windowTitle, domain: domain)
        let policy = PrefillCompatibility.store(excludedApps: excludedApps).policy(for: target)
        if policy.excludesSecureField || !policy.allowsTrainingDataCollection {
            return true
        }
        return false
    }

    @discardableResult
    public func append(
        _ rawEvent: StreamEvent,
        excludedApps: [String] = [],
        now: Date? = nil
    ) -> Bool {
        let timestamp = now ?? rawEvent.ts
        if rawEvent.kind != .speech && rawEvent.kind != .scrawlCapture && rawEvent.kind != .recording {
            guard !Self.isPrivateScene(
                bundleID: rawEvent.bundleID,
                windowTitle: rawEvent.windowTitle,
                url: rawEvent.url,
                excludedApps: excludedApps
            ) else {
                return false
            }
        }

        var event = rawEvent
        event.ts = timestamp
        event.text = Self.compactWhitespace(event.text, maxChars: maxTextPerEvent)
        event.windowTitle = Self.compactWhitespace(event.windowTitle, maxChars: 140)

        if event.kind == .speech || event.kind == .scrawlCapture || event.kind == .recording {
            guard !event.text.isEmpty else { return false }
        } else if event.windowTitle.isEmpty && event.text.isEmpty && (event.url?.isEmpty ?? true) {
            return false
        }

        lock.lock()
        defer { lock.unlock() }

        pruneLocked(now: timestamp)

        // Merge/suppress consecutive duplicates from the same context so the timeline stays crisp.
        if let last = events.last,
           last.kind == event.kind,
           last.bundleID == event.bundleID,
           last.windowTitle == event.windowTitle,
           last.url == event.url {
            if last.text == event.text {
                return false
            }
            if event.kind == .screenChange || event.kind == .windowFocus {
                // Replace consecutive snapshot of the exact same window if within 15s and text grew/updated.
                if timestamp.timeIntervalSince(last.ts) < 15, !event.text.isEmpty {
                    events[events.count - 1] = event
                    return true
                }
            }
        }

        events.append(event)
        if events.count > maxEvents {
            events.removeFirst(events.count - maxEvents)
        }
        return true
    }

    public func clear() {
        lock.lock()
        events.removeAll()
        lock.unlock()
    }

    public func snapshot(now: Date = Date()) -> [StreamEvent] {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(now: now)
        return events
    }

    /// Formats the rolling stream as a compact chronological timeline for Jev and Claude.
    public func renderForPrompt(
        maxChars: Int = 4000,
        now: Date = Date()
    ) -> String {
        let items = snapshot(now: now)
        guard !items.isEmpty, maxChars > 0 else { return "" }

        // Select newest events first until budget is reached, then emit chronologically.
        var selected: [String] = []
        var used = 0
        for event in items.reversed() {
            let line = formatLine(event, now: now)
            let cost = line.count + (selected.isEmpty ? 0 : 1)
            if used + cost > maxChars {
                if selected.isEmpty {
                    selected.append(String(line.prefix(maxChars)))
                }
                break
            }
            selected.append(line)
            used += cost
        }
        return selected.reversed().joined(separator: "\n")
    }

    private func pruneLocked(now: Date) {
        let cutoff = now.addingTimeInterval(-retentionSeconds)
        events.removeAll { $0.ts < cutoff }
    }

    private func formatLine(_ e: StreamEvent, now: Date) -> String {
        let age = formatAge(max(0, Int(now.timeIntervalSince(e.ts))))
        switch e.kind {
        case .speech:
            return "[\(age)] [mic] \"\(e.text)\""
        case .scrawlCapture:
            return "[\(age)] [scrawl] \(e.text)"
        case .recording:
            return "[\(age)] [recording] \(e.text)"
        case .windowFocus, .screenChange:
            var header = e.app
            if !e.windowTitle.isEmpty { header += " — \(e.windowTitle)" }
            if let u = e.url, !u.isEmpty {
                let displayURL = URL(string: u)?.host ?? u
                header += " (\(displayURL))"
            }
            if e.text.isEmpty {
                return "[\(age)] \(header)"
            }
            return "[\(age)] \(header): \(e.text)"
        }
    }

    private func formatAge(_ seconds: Int) -> String {
        if seconds < 5 { return "now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let mins = seconds / 60
        return "\(mins)m ago"
    }

    private static func compactWhitespace(_ raw: String, maxChars: Int) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxChars else { return collapsed }
        return String(collapsed.prefix(maxChars))
    }
}
