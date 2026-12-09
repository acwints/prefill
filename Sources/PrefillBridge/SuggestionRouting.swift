import Foundation

/// Interactive requests answer the field the user is in; prewarm requests speculate in the background.
public enum SuggestMode: Equatable, Sendable {
    case interactive
    case prewarm
}

/// Decides each step of a suggestion request: whether to ask Jev, whether to call the writer, and when to stop.
public enum SuggestionRouting {
    public enum Start: Equatable, Sendable {
        case jev
        case writer(route: String?)
        case skip
    }

    public enum Step: Equatable, Sendable {
        case instant(suggestions: [String], route: String)
        case suppress(reason: String)
        case writer(route: String?)
        case skip
    }

    /// Below this `needs_reply` score a background chat-reply draft is not worth writing.
    public static let prewarmNeedsReplyThreshold = 0.45
    /// Local System One encoders (e.g. Laya) calibrate tighter around 0.45–0.70 on `needs_reply`.
    public static let localPrewarmNeedsReplyThreshold = 0.55
    /// Prewarm without Jev only runs with enough context to say something useful.
    public static let prewarmMinScreenChars = 25

    public static func start(
        mode: SuggestMode,
        hasImage: Bool,
        hasJev: Bool,
        isLocalJev: Bool = false,
        isReplyComposeField: Bool = false,
        screenChars: Int,
        hasRecentStream: Bool
    ) -> Start {
        // Local System One encoders (e.g. Laya 421M) excel at single-line forms, URL bars, and secret gates,
        // but add latency and misclassify multi-line chat/AI composers (Slack, Won Code, Messages) — route those directly to the writer.
        let useJev = hasJev && !(isLocalJev && isReplyComposeField)
        switch mode {
        case .interactive:
            // Screenshot pastes go straight to the vision-capable writer; Jev is text-only.
            if hasImage { return .writer(route: "vision_paste") }
            return useJev ? .jev : .writer(route: isReplyComposeField ? "chat_reply" : nil)
        case .prewarm:
            if useJev { return .jev }
            return screenChars >= prewarmMinScreenChars || hasRecentStream ? .writer(route: "prewarm") : .skip
        }
    }

    public static func afterJev(
        _ outcome: JevRouteOutcome,
        needsReply: Double?,
        mode: SuggestMode,
        localJev: Bool = false
    ) -> Step {
        switch outcome {
        case .instant(let suggestions, let route, _):
            return .instant(suggestions: suggestions, route: route)
        case .suppress(let reason):
            return .suppress(reason: reason)
        case .delegateToWriter(let route):
            let threshold = localJev ? localPrewarmNeedsReplyThreshold : prewarmNeedsReplyThreshold
            if mode == .prewarm, route == "chat_reply", (needsReply ?? 0.6) < threshold {
                return .skip
            }
            return .writer(route: route)
        }
    }

    /// Jev failing never blocks a suggestion; the writer answers instead.
    public static func afterJevFailure(mode: SuggestMode) -> Step {
        .writer(route: nil)
    }
}
