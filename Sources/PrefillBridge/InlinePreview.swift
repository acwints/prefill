import CoreGraphics
import Foundation

public enum PresentationMode: String, Codable, CaseIterable, Sendable {
    /// Replaces the focused text box container with one unified Prefill surface (text + integrated footer bar)
    /// WITHOUT mutating the app's text value until you explicitly accept.
    case ghost
    /// Shows all suggestions in a floating SwiftUI card near the caret.
    case card

    public var displayName: String {
        switch self {
        case .ghost: return "Full box takeover (unified inline)"
        case .card: return "Floating card near cursor"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "card": self = .card
        default: self = .ghost // maps legacy "inline" and "ghost" to .ghost
        }
    }
}

/// Pure field classification helpers used to guard pre-warming, single-line sanitization,
/// and integrated-terminal exclusions.
public enum FieldClassifier {
    private static let searchTerms = [
        "search", "find", "filter", "ask gmail", "spotlight", "lookup", "jump to", "quick switcher"
    ]

    private static let terminalTerms = [
        "terminal", "zsh", "bash", "fish", "tmux", "shell", "screen reader accessibility mode"
    ]

    private static let nonReplyFormTerms = [
        "search", "find", "filter", "to:", "cc:", "bcc:", "subject", "address and search", "url"
    ]

    private static let sensitiveTerms = [
        "password", "passcode", "cvv", "cvc", "card number", "security code",
        "ssn", "social security", "otp", "one-time code", "one time code",
        "verification code", "2fa", "secret", "token", "api key", "pin code"
    ]

    /// Single source of truth for sensitive/secret field labels across Brain observation and safety gates.
    public static func isSensitiveFieldLabel(_ label: String) -> Bool {
        let lower = label.lowercased()
        if sensitiveTerms.contains(where: { lower.contains($0) }) {
            return true
        }
        // Multi-box OTP/PIN inputs commonly expose labels like "Digit 1 of 4" or "Character 2 of 6".
        return lower.range(of: #"^\s*(digit|character)\s+\d+\s+of\s+\d+\s*$"#, options: .regularExpression) != nil
    }

    public static func isSearchField(
        role: String?,
        subrole: String?,
        labels: [String],
        placeholder: String?
    ) -> Bool {
        if role == "AXSearchField" || subrole == "AXSearchField" {
            return true
        }
        let haystack = ([placeholder] + labels.map(Optional.some))
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        return searchTerms.contains { haystack.contains($0) }
    }

    public static func isIntegratedTerminal(
        bundleID: String,
        labels: [String],
        placeholder: String?
    ) -> Bool {
        let editorBundles: Set<String> = [
            "com.todesktop.230313mzl4w4u92", // Cursor
            "com.microsoft.VSCode",
            "com.microsoft.VSCodeInsiders",
            "com.exafunction.windsurf",
        ]
        guard editorBundles.contains(bundleID) else { return false }
        let haystack = ([placeholder] + labels.map(Optional.some))
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        return terminalTerms.contains { haystack.contains($0) }
    }

    /// True only when a focused field looks like a message/email reply compose box (never a search bar or subject field).
    public static func isReplyComposeField(
        role: String?,
        subrole: String?,
        labels: [String],
        placeholder: String?,
        inBrowserChrome: Bool
    ) -> Bool {
        if inBrowserChrome { return false }
        if isSearchField(role: role, subrole: subrole, labels: labels, placeholder: placeholder) {
            return false
        }
        let haystack = ([placeholder] + labels.map(Optional.some))
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        if nonReplyFormTerms.contains(where: { haystack.contains($0) }) {
            return false
        }
        // Multiline compose areas or explicitly labeled message/reply boxes qualify.
        if role == "AXTextArea" || role == "AXWebArea" || role == "AXDocument" {
            return true
        }
        return haystack.contains("message") || haystack.contains("reply") || haystack.contains("compose")
    }

    /// Strips newlines on single-line fields so accepting a suggestion can NEVER trigger an unintended form submit.
    public static func sanitize(_ text: String, isSingleLine: Bool) -> String {
        guard isSingleLine else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Formats accepted text for insertion. When accepted with the Spacebar, appends a trailing
    /// space so the cursor advances and the user can immediately keep typing — except for URLs,
    /// browser address bars, emails, or text that already ends in whitespace.
    public static func textForAcceptance(
        _ text: String,
        viaSpace: Bool,
        inBrowserChrome: Bool,
        descriptors: [String: String] = [:]
    ) -> String {
        guard viaSpace, !text.isEmpty else { return text }
        if text.last?.isWhitespace == true { return text }
        if inBrowserChrome { return text }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        // Never append a space to URLs or bare domains.
        if !trimmed.contains(" ") {
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") {
                return text
            }
            if looksLikeEmail(trimmed) {
                return text
            }
            let domainSuffixes = [".com", ".org", ".net", ".io", ".ai", ".dev", ".co", ".edu", ".gov", ".app", ".tv"]
            if domainSuffixes.contains(where: { lower.hasSuffix($0) || lower.contains("\($0)/") }) {
                return text
            }
        }

        // Skip trailing space in explicit email/URL form fields.
        let descHaystack = descriptors.values.joined(separator: " ").lowercased()
        if descHaystack.contains("email") || descHaystack.contains("e-mail") || descHaystack.contains("website") {
            return text
        }

        return text + " "
    }

    private static func looksLikeEmail(_ s: String) -> Bool {
        guard let at = s.firstIndex(of: "@"), at != s.startIndex else { return false }
        let domain = s[s.index(after: at)...]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
    }
}

/// Pure geometry resolver for Prefill's unified full-element takeover container.
public enum ContainerLayout {
    /// Picks the tightest enclosing composer container (e.g. Slack's full rounded message box or T3 Code's
    /// composer card) from ancestor rects around `fieldRect`, never swallowing whole windows or sidebars.
    public static func selectEnclosingContainer(
        fieldRect: CGRect,
        ancestorRects: [CGRect],
        maxContainerHeight: CGFloat = 190
    ) -> CGRect {
        var best = fieldRect
        for cand in ancestorRects {
            guard cand.width >= fieldRect.width - 8,
                  cand.width <= fieldRect.width + 90,
                  cand.height >= fieldRect.height,
                  cand.height <= maxContainerHeight else {
                continue
            }
            // Must roughly share the same horizontal span and enclose the field vertically.
            let wrapsX = cand.minX <= fieldRect.minX + 12 && cand.maxX >= fieldRect.maxX - 12
            let wrapsY = cand.minY <= fieldRect.minY + 12 && cand.maxY >= fieldRect.maxY - 12
            guard wrapsX && wrapsY else { continue }
            if cand.height > best.height {
                best = cand
            }
        }
        return best
    }

    /// Computes the exact global Cocoa frame for the unified full-element takeover box:
    /// - Matches wide composers (`Slack`, `T3 Code`, `Messages`, `Claude`) 1:1 when the suggestion fits.
    /// - Smoothly expands upward (lower half of screen) or downward (upper half) when text wraps beyond the box
    ///   or when a compact single-line box needs room for the integrated footer bar.
    public static func takeoverFrame(
        containerRect: CGRect,
        measuredTextHeight: CGFloat,
        visibleScreenFrame vf: CGRect,
        fullScreenFrame fullFrame: CGRect? = nil,
        minWidth: CGFloat = 320,
        footerHeight: CGFloat = 30,
        verticalPadding: CGFloat = 22
    ) -> CGRect {
        let bounds = fullFrame ?? vf
        let panelW = min(max(containerRect.width, minWidth), max(240, bounds.width - 16))
        let requiredH = min(260, max(22, ceil(measuredTextHeight)) + verticalPadding + footerHeight)
        let baseH = min(containerRect.height, 260)
        let panelH = max(baseH, requiredH)

        var x = containerRect.minX
        let minX = min(vf.minX + 8, max(bounds.minX + 2, containerRect.minX))
        let maxX = max(vf.maxX - panelW - 8, min(bounds.maxX - panelW - 2, containerRect.minX))
        x = min(max(x, minX), maxX)

        var y: CGFloat
        if panelH <= baseH + 1 {
            // Exact 1:1 vertical fit over the container!
            y = containerRect.minY
        } else if containerRect.midY < vf.midY {
            // Lower half of screen (Slack, T3 Code, Messages, Claude): anchor bottom edge & grow upward.
            y = containerRect.minY
        } else {
            // Upper half of screen (Chrome URL bar, Gmail search, top forms): anchor top edge & grow downward.
            y = containerRect.maxY - panelH
        }
        // In full-screen apps or when the Dock sits below the app's composer, containerRect.minY can be below
        // visibleFrame.minY (which reserves Dock height). Never shove the takeover box upward off the text box.
        let minY = min(vf.minY + 8, max(bounds.minY + 2, containerRect.minY))
        let maxY = max(vf.maxY - panelH - 8, min(bounds.maxY - panelH - 2, containerRect.maxY - panelH))
        y = min(max(y, minY), maxY)

        return CGRect(x: x.rounded(), y: y.rounded(), width: panelW.rounded(), height: panelH.rounded())
    }
}
