import AppKit
import AutocompleteCore
import PrefillBridge

/// Background drafting for fields the user is likely to use next: the best empty field on a page that just
/// changed, or one the pointer is approaching. Results land in `cache` for an instant answer on focus.
@MainActor
final class Prewarmer {
    let cache = PrewarmCache(ttl: 90, maxEntries: 36, maxSpeculationsPerMinute: 8)

    private let suggester: Suggester
    private let stream: StreamWatcher
    private let fieldControl: AppFieldControl
    private var lastAttempt: [PrewarmKey: Date] = [:]

    /// Minimum time between attempts for the same field.
    static let retryInterval: TimeInterval = 12
    /// Pointer distance around a field that counts as approaching it.
    static let hoverHalo: CGFloat = 56

    init(suggester: Suggester, stream: StreamWatcher, fieldControl: AppFieldControl) {
        self.suggester = suggester
        self.stream = stream
        self.fieldControl = fieldControl
    }

    func pageChanged(_ page: PageSnapshot, config: Config) {
        guard config.liveStream, config.prewarm else { return }
        guard let field = PrewarmCache.selectFieldToPrewarm(
            bundleID: page.bundleID,
            windowTitle: page.windowTitle,
            url: page.url,
            text: page.text,
            fields: page.fields,
            excludedApps: config.excludedApps
        ) else { return }
        prewarm(field, page: page, config: config)
    }

    func pointerMoved(to mouseCocoa: NSPoint, config: Config) {
        guard config.prewarm,
              let page = stream.latestPage,
              Date().timeIntervalSince(page.capturedAt) <= 15,
              !page.fields.isEmpty,
              let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == page.bundleID,
              front.processIdentifier != getpid(),
              let hovered = HoverProximity.hoveredField(mouseCocoa: mouseCocoa, fields: page.fields, halo: Self.hoverHalo)
        else { return }
        prewarm(hovered, page: page, config: config)
    }

    private func prewarm(_ field: DiscoveredField, page: PageSnapshot, config: Config) {
        guard !fieldControl.isPaused(page.bundleID),
              !StreamBuffer.isPrivateScene(bundleID: page.bundleID, windowTitle: page.windowTitle, url: page.url, excludedApps: config.excludedApps)
        else { return }
        let labels = [field.label, field.placeholder].filter { !$0.isEmpty }
        if FieldClassifier.isIntegratedTerminal(bundleID: page.bundleID, labels: labels, placeholder: field.placeholder) { return }

        let key = PrewarmKey(bundleID: page.bundleID, windowTitle: page.windowTitle, fieldKey: field.fieldKey)
        let now = Date()
        if let last = lastAttempt[key], now.timeIntervalSince(last) < Self.retryInterval { return }
        guard cache.beginInFlight(key: key, screenText: page.text, now: now) else { return }
        guard cache.consumeSpeculationBudget(now: now) else {
            cache.completeInFlight(key: key, suggestions: nil, source: "prewarm", screenText: page.text, now: now)
            return
        }
        lastAttempt[key] = now

        let ctx = Self.syntheticContext(field: field, page: page, recentStream: stream.recentContext(maxChars: 3000))
        let screenText = page.text
        Task { [suggester, cache] in
            let outcome = try? await suggester.suggest(ctx, mode: .prewarm, config: config)?.get()
            cache.completeInFlight(key: key, suggestions: outcome?.suggestions, source: outcome?.source ?? "prewarm", screenText: screenText)
        }
    }

    /// A field context built from the page snapshot, since the field is not focused yet.
    private static func syntheticContext(field: DiscoveredField, page: PageSnapshot, recentStream: String) -> FieldContext {
        let raw = TextFieldContext(
            beforeCursor: "",
            target: AppTarget(
                bundleIdentifier: page.bundleID,
                appName: page.appName,
                windowTitle: page.windowTitle,
                domain: page.url.flatMap { URL(string: $0)?.host }
            ),
            placeholder: field.placeholder.isEmpty ? nil : field.placeholder,
            labels: field.label.isEmpty ? [] : [field.label]
        )
        var descriptors: [String: String] = [:]
        if !field.label.isEmpty { descriptors["label"] = field.label }
        if !field.placeholder.isEmpty { descriptors["placeholder"] = field.placeholder }
        return FieldContext(
            appName: page.appName,
            bundleID: page.bundleID,
            windowTitle: page.windowTitle,
            pageURL: page.url,
            role: field.role,
            subrole: field.subrole,
            descriptors: descriptors,
            textBefore: "",
            textAfter: "",
            screenBefore: page.text,
            screenAfter: "",
            recentStream: recentStream,
            inBrowserChrome: false,
            anchorCocoaRect: nil,
            fieldCocoaRect: field.cocoaRect,
            fieldAXRect: nil,
            sampledBackground: nil,
            pid: nil,
            rawContext: raw
        )
    }
}
