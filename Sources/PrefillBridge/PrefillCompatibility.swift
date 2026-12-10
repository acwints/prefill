import AppCompatibility
import AutocompleteCore
import Foundation
import TextInsertion

public struct FieldPolicyDecision: Equatable {
    public var shouldSuggest: Bool
    public var allowsLearning: Bool
    public var isBrowserChrome: Bool
    public var policy: CompletionPolicy

    public init(
        shouldSuggest: Bool,
        allowsLearning: Bool,
        isBrowserChrome: Bool,
        policy: CompletionPolicy
    ) {
        self.shouldSuggest = shouldSuggest
        self.allowsLearning = allowsLearning
        self.isBrowserChrome = isBrowserChrome
        self.policy = policy
    }
}

/// Bridges KeyType's `AppCompatibilityStore`, `SuffixOverlapGuard`, and `InsertionPlanner`
/// to Prefill's semantics (notably: allowing browser address/URL bars while preserving all
/// password-manager, secure-field, and per-app safety rules).
public enum PrefillCompatibility {
    /// Async suggestions must still belong to the same app, page, and field text when they arrive.
    public static func isCurrentSuggestion(expected: TextFieldContext, current: TextFieldContext) -> Bool {
        expected.target == current.target
            && expected.beforeCursor == current.beforeCursor
            && expected.afterCursor == current.afterCursor
            && expected.labels == current.labels
            && expected.placeholder == current.placeholder
    }

    public static let browserBundleIdentifiers: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "com.google.Chrome.canary",
        "com.apple.Safari",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta",
        "com.microsoft.edgemac.Dev",
        "com.microsoft.edgemac.Canary",
        "org.mozilla.firefox",
        "com.vivaldi.Vivaldi",
        "org.chromium.Chromium",
        "com.openai.atlas",
        "com.operasoftware.Opera",
    ]

    public static func isBrowser(_ bundleIdentifier: String) -> Bool {
        browserBundleIdentifiers.contains(bundleIdentifier)
    }

    public static func isBrowserChrome(_ context: TextFieldContext) -> Bool {
        isBrowser(context.target.bundleIdentifier)
            && !context.traits.isWebField
            && context.target.domain == nil
    }

    public static func store(excludedApps: [String]) -> AppCompatibilityStore {
        AppCompatibilityStore(userDisabledBundleIdentifiers: Set(excludedApps))
    }

    public static func decision(
        for context: TextFieldContext,
        excludedApps: [String]
    ) -> FieldPolicyDecision {
        let compatibilityStore = store(excludedApps: excludedApps)
        let policy = compatibilityStore.policy(for: context)
        let browserChrome = isBrowserChrome(context)
        let userExcluded = excludedApps.contains(context.target.bundleIdentifier)
        let labels = context.labels + [context.placeholder].compactMap { $0 }
        let isSensitive = policy.excludesSecureField
            || context.traits.isSecureTextEntry
            || context.traits.isPasswordField
            || context.traits.isPasswordManagerContext
            || labels.contains(where: FieldClassifier.isSensitiveFieldLabel)
        let isIntegratedTerminal = FieldClassifier.isIntegratedTerminal(
            bundleID: context.target.bundleIdentifier,
            labels: context.labels,
            placeholder: context.placeholder
        )

        if userExcluded || isSensitive || isIntegratedTerminal {
            return FieldPolicyDecision(
                shouldSuggest: false,
                allowsLearning: false,
                isBrowserChrome: browserChrome,
                policy: policy
            )
        }

        // KeyType disables Safari/Chrome chrome fields because inline ghost-text doesn't fit
        // address bars. Prefill explicitly wants URL-bar suggestions.
        if browserChrome {
            let appPolicy = compatibilityStore.policy(for: context.target)
            let enabled = appPolicy.isCompletionEnabled
            return FieldPolicyDecision(
                shouldSuggest: enabled,
                allowsLearning: enabled && appPolicy.allowsTrainingDataCollection,
                isBrowserChrome: true,
                policy: appPolicy
            )
        }

        return FieldPolicyDecision(
            shouldSuggest: policy.isCompletionEnabled,
            allowsLearning: policy.isCompletionEnabled && policy.allowsTrainingDataCollection,
            isBrowserChrome: false,
            policy: policy
        )
    }

    /// Removes or trims mid-line completions that duplicate text already present after the cursor,
    /// and strips newlines on single-line fields so accepting never triggers an unintended submit.
    public static func filterSuggestions(
        _ suggestions: [String],
        context: TextFieldContext,
        isSingleLine: Bool = false
    ) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in suggestions {
            var candidate = FieldClassifier.sanitize(raw, isSingleLine: isSingleLine)
            if !context.afterCursor.isEmpty {
                if SuffixOverlapGuard.duplicatesExactSuffixPrefix(
                    completion: candidate,
                    afterCursor: context.afterCursor
                ) {
                    continue
                }
                if let keepCount = SuffixOverlapGuard.nonDuplicatingPrefixLength(
                    completion: candidate,
                    beforeCursor: context.beforeCursor,
                    afterCursor: context.afterCursor
                ) {
                    if keepCount == 0 { continue }
                    candidate = String(candidate.prefix(keepCount))
                }
            }
            guard !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            if seen.insert(candidate).inserted {
                out.append(candidate)
            }
        }
        return out
    }

    /// Plans text insertion using KeyType's per-app compatibility table.
    /// Prefers direct Unicode keystroke injection (zero clipboard touch!) for short single-line
    /// suggestions so the user's clipboard can never accidentally leak into a slow browser/Electron app,
    /// and uses clipboard paste for multi-line or long (>120 char) replies (and Google Docs).
    public static func insertionPlan(
        for text: String,
        context: TextFieldContext,
        excludedApps: [String]
    ) -> InsertionPlan {
        let planner = InsertionPlanner(compatibilityStore: store(excludedApps: excludedApps))
        var plan = planner.plan(candidate: CompletionCandidate(text: text), context: context)
        let isGoogleDocs = context.target.domain?.lowercased().contains("docs.google.com") == true
        let isShortSingleLine = !text.contains("\n") && !text.contains("\r") && text.count <= 120

        if isShortSingleLine && !isGoogleDocs {
            plan.strategy = .chunkedStringInjection(size: 8)
        } else if case .chunkedStringInjection = plan.strategy, !isShortSingleLine {
            plan.strategy = .pasteboardPaste
        }
        return plan
    }
}
