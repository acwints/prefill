import Foundation

/// What was on screen, for telemetry when it is accepted, dismissed or typed over.
public struct ShownSuggestion: Equatable, Sendable {
    public var source: String
    public var route: String?
    public var bundleID: String
    public var latencyMs: Int
    public var count: Int

    public init(source: String, route: String?, bundleID: String, latencyMs: Int, count: Int) {
        self.source = source
        self.route = route
        self.bundleID = bundleID
        self.latencyMs = latencyMs
        self.count = count
    }
}

public enum SessionEvent: Equatable, Sendable {
    /// A key resolved by `KeybindingPolicy` while suggestions are visible (next/prev need no session change).
    case overlayKey(KeyAction)
    /// A suggestion was accepted; `inserted` is false when sanitising left nothing to type.
    case accepted(index: Int, inserted: Bool)
    case returnKey
    case escapeKey
    case otherKey(hasModifiers: Bool)
    /// ⌘V of a recording or screenshot: the paste goes through and pending work stops.
    case pasteIntercepted
    /// Scrolling or a ⌘/⌃ chord.
    case navigation
    case outsideClick(overlayVisible: Bool)
    /// Focus moved to a different field.
    case focusedNewField
    /// User clicked back into the currently-focused empty field after dismissing suggestions.
    case refocusedEmptyField
    /// The same field changed underneath visible suggestions.
    case fieldChanged
    /// Focus left any eligible field, the app changed, or Prefill was disabled or paused.
    case leftField
    /// The focused app has suggestions paused.
    case appPaused(sameField: Bool)
    /// The per-app suggestion setting changed.
    case appSettingChanged
    /// A screenshot paste into an empty field starts a fresh request.
    case imagePasteFocused
    case presented(ShownSuggestion)
}

public enum SessionEffect: Equatable, Sendable {
    /// Cancel debounced and in-flight requests and hide the overlay.
    case cancelPending
    case schedule(after: TimeInterval)
    /// Hand the field's text to memory; `learn` is false when nothing was typed or accepted.
    case commitFieldText(learn: Bool, accepted: Bool)
    case invalidatePrewarmWindow
    case record(TelemetryKind, ShownSuggestion, acceptedIndex: Int?)
}

/// The input policy for one focused field: when to fetch, when a result is stale, and what each key means.
/// Pure state; the controller performs the effects.
public struct SuggestionSession: Equatable, Sendable {
    public static let newLineDelay: TimeInterval = 0.75
    public static let focusDelay: TimeInterval = 0.04
    public static let settingChangeDelay: TimeInterval = 0.15

    public private(set) var generation = 0
    public private(set) var typedInField = false
    public private(set) var acceptedInField = false
    public private(set) var newLineArmed = false
    public private(set) var shown: ShownSuggestion?

    public init() {}

    /// Whether a scheduled fetch should run at all.
    public var mayFetch: Bool { newLineArmed || (!typedInField && !acceptedInField) }

    /// Whether the field's current text allows a suggestion: empty and untouched, or a blank line after Return.
    public func allowsSuggestion(fieldIsEmpty: Bool, onBlankTrailingLine: Bool) -> Bool {
        (fieldIsEmpty && !typedInField && !acceptedInField) || (newLineArmed && onBlankTrailingLine)
    }

    /// Starts a request and returns its generation; results from older generations are stale.
    public mutating func beginRequest() -> Int {
        generation += 1
        return generation
    }

    public func isCurrent(_ generation: Int) -> Bool { generation == self.generation }

    @discardableResult
    public mutating func handle(_ event: SessionEvent) -> [SessionEffect] {
        switch event {
        case .overlayKey(let action):
            switch action {
            case .dismiss:
                let effects = record(.dismissed)
                newLineArmed = false
                return effects + cancel()
            case .passThrough:
                return record(.typedOver)
            case .next, .prev, .accept:
                return []
            }

        case .accepted(let index, let inserted):
            let wasShown = shown
            var effects = cancel()
            guard inserted else { return effects }
            acceptedInField = true
            newLineArmed = false
            effects.append(.invalidatePrewarmWindow)
            if let wasShown { effects.append(.record(.accepted, wasShown, acceptedIndex: index)) }
            return effects

        case .returnKey:
            var effects = cancel()
            effects.append(commit())
            effects.append(.invalidatePrewarmWindow)
            newLineArmed = true
            effects.append(.schedule(after: Self.newLineDelay))
            return effects

        case .escapeKey:
            newLineArmed = false
            return cancel()

        case .otherKey(let hasModifiers):
            var effects = cancel()
            if !hasModifiers {
                typedInField = true
                if newLineArmed { effects.append(.schedule(after: Self.newLineDelay)) }
            }
            return effects

        case .pasteIntercepted, .navigation, .fieldChanged, .appSettingChanged:
            return cancel()

        case .outsideClick(let overlayVisible):
            let effects = overlayVisible ? record(.dismissed) : []
            newLineArmed = false
            return effects + cancel()

        case .focusedNewField:
            var effects = cancel()
            effects.append(commit())
            newLineArmed = false
            effects.append(.schedule(after: Self.focusDelay))
            return effects

        case .refocusedEmptyField:
            guard mayFetch else { return [] }
            var effects = cancel()
            effects.append(.schedule(after: Self.focusDelay))
            return effects

        case .leftField:
            var effects = cancel()
            effects.append(commit())
            newLineArmed = false
            return effects

        case .appPaused(let sameField):
            var effects = cancel()
            if !sameField {
                effects.append(commit())
                newLineArmed = false
            }
            return effects

        case .imagePasteFocused:
            typedInField = false
            acceptedInField = false
            return []

        case .presented(let suggestion):
            shown = suggestion
            return []
        }
    }

    private mutating func cancel() -> [SessionEffect] {
        generation += 1
        shown = nil
        return [.cancelPending]
    }

    private mutating func commit() -> SessionEffect {
        let effect = SessionEffect.commitFieldText(learn: typedInField || acceptedInField, accepted: acceptedInField)
        typedInField = false
        acceptedInField = false
        return effect
    }

    private mutating func record(_ kind: TelemetryKind) -> [SessionEffect] {
        guard let shown else { return [] }
        self.shown = nil
        return [.record(kind, shown, acceptedIndex: nil)]
    }
}
