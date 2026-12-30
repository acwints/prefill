import Foundation

public struct JevEndpoint: Equatable, Sendable {
    public var url: URL
    public var apiKey: String?
    public var model: String
    public var providerName: String

    public init(url: URL, apiKey: String?, model: String, providerName: String) {
        self.url = url
        self.apiKey = apiKey
        self.model = model
        self.providerName = providerName
    }

    public static func resolve(
        typesafeApiKey: String?,
        openrouterApiKey: String?,
        modelOverride: String? = nil,
        baseURLOverride: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> JevEndpoint? {
        let customBase = nonEmpty(baseURLOverride) ?? nonEmpty(environment["JEV_BASE_URL"]) ?? nonEmpty(environment["TYPESAFE_BASE_URL"])
        if let customBase, let localURL = systemOneURL(base: customBase), isLoopback(localURL) {
            return JevEndpoint(
                url: localURL,
                apiKey: nonEmpty(typesafeApiKey) ?? nonEmpty(environment["TYPESAFE_API_KEY"]),
                model: nonEmpty(modelOverride) ?? nonEmpty(environment["JEV_MODEL"]) ?? "laya",
                providerName: "local"
            )
        }

        let tsKey = nonEmpty(typesafeApiKey) ?? nonEmpty(environment["TYPESAFE_API_KEY"])
        if let tsKey {
            let base = customBase ?? "https://api.typesafe.ai"
            if let url = systemOneURL(base: base) {
                return JevEndpoint(
                    url: url,
                    apiKey: tsKey,
                    model: nonEmpty(modelOverride) ?? nonEmpty(environment["JEV_MODEL"]) ?? "jev-1.13.0",
                    providerName: "typesafe"
                )
            }
        }

        let orKey = nonEmpty(openrouterApiKey) ?? nonEmpty(environment["OPENROUTER_API_KEY"])
        if let orKey, let url = URL(string: nonEmpty(baseURLOverride) ?? "https://openrouter.ai/api/alpha/decisions") {
            return JevEndpoint(
                url: url,
                apiKey: orKey,
                model: nonEmpty(modelOverride) ?? nonEmpty(environment["JEV_MODEL"]) ?? "typesafe/jev-1.13",
                providerName: "openrouter"
            )
        }

        return nil
    }

    private static func systemOneURL(base: String) -> URL? {
        let trimmed = base.trimmingCharacters(in: CharacterSet(charactersIn: "/").union(.whitespacesAndNewlines))
        let urlString = (trimmed.hasSuffix("/v1/systemone") || trimmed.hasSuffix("/decisions"))
            ? trimmed
            : "\(trimmed)/v1/systemone"
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }

    private static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

public struct JevInput: Equatable, Sendable {
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    public var pageURL: String?
    public var role: String
    public var descriptors: [String: String]
    public var inBrowserChrome: Bool
    public var textBefore: String
    public var textAfter: String
    public var screenBefore: String
    public var screenAfter: String
    public var recentStream: String
    public var profileCandidates: [ProfileCandidate]
    public var urlCandidates: [URLCandidate]
    public var recentCandidates: [RecentCandidate]

    public init(
        appName: String,
        bundleID: String,
        windowTitle: String = "",
        pageURL: String? = nil,
        role: String = "",
        descriptors: [String: String] = [:],
        inBrowserChrome: Bool = false,
        textBefore: String = "",
        textAfter: String = "",
        screenBefore: String = "",
        screenAfter: String = "",
        recentStream: String = "",
        profileCandidates: [ProfileCandidate] = [],
        urlCandidates: [URLCandidate] = [],
        recentCandidates: [RecentCandidate] = []
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.pageURL = pageURL
        self.role = role
        self.descriptors = descriptors
        self.inBrowserChrome = inBrowserChrome
        self.textBefore = textBefore
        self.textAfter = textAfter
        self.screenBefore = screenBefore
        self.screenAfter = screenAfter
        self.recentStream = recentStream
        self.profileCandidates = profileCandidates
        self.urlCandidates = urlCandidates
        self.recentCandidates = recentCandidates
    }
}

public struct JevAnswer: Equatable, Decodable, Sendable {
    public var type: String?
    public var choice: String?
    public var confidence: Double?
    public var probabilities: [String: Double]?
    public var noul: Double?
    public var score: Double?

    public init(
        type: String? = nil,
        choice: String? = nil,
        confidence: Double? = nil,
        probabilities: [String: Double]? = nil,
        noul: Double? = nil,
        score: Double? = nil
    ) {
        self.type = type
        self.choice = choice
        self.confidence = confidence
        self.probabilities = probabilities
        self.noul = noul
        self.score = score
    }
}

public struct JevResponse: Equatable, Decodable, Sendable {
    public var model: String?
    public var answers: [String: JevAnswer]

    public init(model: String? = nil, answers: [String: JevAnswer]) {
        self.model = model
        self.answers = answers
    }
}

public enum JevRouteOutcome: Equatable, Sendable {
    case instant(suggestions: [String], route: String, topConfidence: Double)
    case suppress(reason: String)
    case delegateToWriter(route: String)
}

public struct BuiltJevRequest {
    public var body: [String: Any]
    public var profileOptionMap: [String: String] // optionKey -> insertableSuffix
    public var urlOptionMap: [String: String]     // optionKey -> insertableSuffix
    public var recentOptionMap: [String: String]  // optionKey -> insertableSuffix
}

public enum JevRouter {
    public static let noneOption = "__none__"
    public static let maxProfileOptions = 60
    public static let maxURLOptions = 45
    public static let maxRecentOptions = 15

    public static func buildRequest(input: JevInput, model: String, compact: Bool = false) -> BuiltJevRequest {
        if compact {
            return buildCompactRequest(input: input, model: model)
        }
        var fieldObj: [String: Any] = [
            "role": input.role,
            "in_browser_chrome": input.inBrowserChrome,
        ]
        if !input.descriptors.isEmpty {
            fieldObj["descriptors"] = input.descriptors
        }

        var state: [String: Any] = [
            "app": "\(input.appName) (\(input.bundleID))",
            "field": fieldObj,
            "text_before_cursor": String(input.textBefore.suffix(1200)),
        ]
        if !input.windowTitle.isEmpty { state["window_title"] = input.windowTitle }
        if let url = input.pageURL, !url.isEmpty { state["page_url"] = url }
        if !input.textAfter.isEmpty { state["text_after_cursor"] = String(input.textAfter.prefix(400)) }
        if !input.screenBefore.isEmpty { state["screen_before"] = String(input.screenBefore.suffix(2400)) }
        if !input.screenAfter.isEmpty { state["screen_after"] = String(input.screenAfter.prefix(400)) }
        if !input.recentStream.isEmpty { state["recent_stream"] = String(input.recentStream.suffix(1200)) }

        var questions: [String: Any] = [
            "route": [
                "type": "choice",
                "instructions": "Classify what kind of input the focused field expects right now, using the app, field descriptors, surrounding screen text, and any text already typed before the cursor.",
                "criteria": [
                    "personal_fact": "A personal, contact, or profile field about the user (first name, last name, full name, email, phone, street address, city, state, postal code, country, company, job title, website, birthday, handle).",
                    "url": "A browser address bar or website URL field where the user wants to navigate to a website or domain.",
                    "chat_reply": "A chat, messaging, or email reply box where the user responds to a conversation.",
                    "prose": "Free-form writing, search query, note, document, email body, or comment requiring newly generated text.",
                    "code_or_command": "Source code, terminal command, regex, or technical identifier.",
                    "secret": "A password, passcode, 2FA/OTP verification code, credit card number, CVV, SSN, API key, or private secret that must NOT be autocompleted.",
                    "nothing": "The field is already complete, non-editable, or lacks enough context for a useful suggestion.",
                ],
            ]
        ]

        if !input.inBrowserChrome {
            questions["needs_reply"] = [
                "type": "noul",
                "instructions": "If this is a chat, messaging, or email reply field, is there a recent message or question from another person in `screen_before` waiting for a reply from the user?",
                "criteria": [
                    "true": "There is a visible recent message or question from someone else that has not yet been answered by the user.",
                    "false": "There is no incoming message to reply to, the user sent the last message, or this is not a conversation field.",
                ],
            ]
        }

        var profileOptionMap: [String: String] = [:]
        if !input.inBrowserChrome {
            var criteria: [String: Any] = [
                noneOption: "None of these profile values fits the focused field."
            ]
            var idx = 0
            for candidate in input.profileCandidates {
                guard idx < maxProfileOptions else { break }
                guard let suffix = CandidateMatcher.insertableSuffix(
                    candidate: candidate.value,
                    textBefore: input.textBefore,
                    isURL: false
                ) else { continue }
                let key = "p_\(idx)"
                profileOptionMap[key] = suffix
                criteria[key] = "\(candidate.label): \(candidate.value)"
                idx += 1
            }
            if !profileOptionMap.isEmpty {
                questions["pick_profile"] = [
                    "type": "choice",
                    "instructions": "If the focused field asks for one of the user's personal profile details, pick the matching option. Otherwise pick \(noneOption).",
                    "criteria": criteria,
                ]
            }
        }

        var urlOptionMap: [String: String] = [:]
        let wantsURLCandidates = input.inBrowserChrome || looksLikeURLField(input)
        if wantsURLCandidates {
            var criteria: [String: Any] = [
                noneOption: "None of these sites fits, or the user is entering a search query instead of a URL."
            ]
            var idx = 0
            for candidate in input.urlCandidates {
                guard idx < maxURLOptions else { break }
                guard let suffix = CandidateMatcher.insertableSuffix(
                    candidate: candidate.value,
                    textBefore: input.textBefore,
                    isURL: true
                ) else { continue }
                let key = "u_\(idx)"
                urlOptionMap[key] = suffix
                criteria[key] = candidate.display
                idx += 1
            }
            if !urlOptionMap.isEmpty {
                questions["pick_url"] = [
                    "type": "choice",
                    "instructions": "If the focused field is a browser address bar or website input, pick the website the user is most likely navigating to next. Otherwise pick \(noneOption).",
                    "criteria": criteria,
                ]
            }
        }

        var recentOptionMap: [String: String] = [:]
        if !input.inBrowserChrome {
            var criteria: [String: Any] = [
                noneOption: "None of these previously accepted inputs fits the current field."
            ]
            var idx = 0
            for candidate in input.recentCandidates {
                guard idx < maxRecentOptions else { break }
                guard candidate.value.count <= 120,
                      let suffix = CandidateMatcher.insertableSuffix(
                          candidate: candidate.value,
                          textBefore: input.textBefore,
                          isURL: false
                      ) else { continue }
                let key = "r_\(idx)"
                recentOptionMap[key] = suffix
                criteria[key] = "[\(candidate.field)] \(candidate.value)"
                idx += 1
            }
            if !recentOptionMap.isEmpty {
                questions["pick_recent"] = [
                    "type": "choice",
                    "instructions": "If the user is repeating one of their previously accepted values in this app for this field, pick it. Otherwise pick \(noneOption).",
                    "criteria": criteria,
                ]
            }
        }

        let body: [String: Any] = [
            "model": model,
            "state": state,
            "questions": questions,
        ]
        return BuiltJevRequest(
            body: body,
            profileOptionMap: profileOptionMap,
            urlOptionMap: urlOptionMap,
            recentOptionMap: recentOptionMap
        )
    }

    /// Compact, human-readable single-question slot classifier tuned for local System One encoders (e.g. Laya 421M).
    /// Strips AX/CSS jargon and unrelated recent-stream code noise so Laya runs in ~35ms with ~95% precision.
    private static func buildCompactRequest(input: JevInput, model: String) -> BuiltJevRequest {
        var stateLines: [String] = []
        stateLines.append("App: \(input.appName)")
        if !input.windowTitle.isEmpty {
            stateLines.append("Page: \(String(input.windowTitle.prefix(80)))")
        }
        if input.inBrowserChrome {
            stateLines.append("Field: Browser address bar")
        } else {
            let label = input.descriptors["label"] ?? input.descriptors["title"] ?? input.descriptors["description"]
            let placeholder = input.descriptors["placeholder"]
            let help = input.descriptors["help"]
            if let label, !label.isEmpty {
                stateLines.append("Field label: \(String(label.prefix(80)))")
            }
            if let placeholder, !placeholder.isEmpty, placeholder != label {
                stateLines.append("Placeholder: \(String(placeholder.prefix(80)))")
            }
            if label == nil, placeholder == nil, let help, !help.isEmpty {
                stateLines.append("Field help: \(String(help.prefix(80)))")
            }
        }
        if !input.textBefore.isEmpty {
            stateLines.append("Typed: \(String(input.textBefore.suffix(60)))")
        }
        let stateText = stateLines.joined(separator: ". ") + "."

        let questions: [String: Any] = [
            "slot": [
                "type": "choice",
                "instructions": "Which specific type of form field is this?",
                "criteria": [
                    "first_name": "First name or given name field",
                    "last_name": "Last name or surname field",
                    "full_name": "Full name, display name, or your name field",
                    "email": "Email address field",
                    "phone": "Phone number or mobile number field",
                    "street_address": "Street address or mailing address field",
                    "city": "City or town field",
                    "state": "State, province, or region field",
                    "postal_code": "ZIP code or postal code field",
                    "url": "Browser address bar or website URL field",
                    "secret": "Password, PIN, 2FA verification code, OTP, credit card number, CVV, or API key",
                    "other": "Search bar, title, chat message, comment, rename, guests, command menu, or anything else",
                ],
            ]
        ]

        return BuiltJevRequest(
            body: ["model": model, "state": stateText, "questions": questions],
            profileOptionMap: [:],
            urlOptionMap: [:],
            recentOptionMap: [:]
        )
    }

    public static func decide(
        response: JevResponse,
        built: BuiltJevRequest,
        input: JevInput,
        maxSuggestions: Int = 3,
        localCalibration: Bool = false
    ) -> JevRouteOutcome {
        let limit = max(1, maxSuggestions)
        if let slotAnswer = response.answers["slot"] {
            return decideFromSlot(slotAnswer, input: input, limit: limit)
        }
        let routeAnswer = response.answers["route"]
        let route = routeAnswer?.choice ?? "prose"
        let routeConfidence = routeAnswer?.confidence ?? routeAnswer?.probabilities?[route] ?? 0
        let secretProb = routeAnswer?.probabilities?["secret"] ?? (route == "secret" ? routeConfidence : 0)

        // 1. Hard safety gate: never suggest on secrets.
        if route == "secret" || secretProb >= 0.35 {
            return .suppress(reason: "secret(\(String(format: "%.2f", secretProb)))")
        }

        // 2. High-confidence "nothing" gate.
        if route == "nothing", routeConfidence >= 0.65 {
            return .suppress(reason: "nothing(\(String(format: "%.2f", routeConfidence)))")
        }

        // 3. Browser address bar / URL value picker.
        if (route == "url" || input.inBrowserChrome),
           let urlAnswer = response.answers["pick_url"] {
            let noneProb = urlAnswer.probabilities?[noneOption] ?? (urlAnswer.choice == noneOption ? (urlAnswer.confidence ?? 1) : 0)
            let ranked = topChoices(
                answer: urlAnswer,
                optionMap: built.urlOptionMap,
                minTopProbability: input.inBrowserChrome ? 0.15 : 0.35,
                minSecondaryProbability: 0.03,
                limit: limit
            )
            if !ranked.isEmpty, noneProb < 0.6 {
                return .instant(suggestions: ranked.map(\.value), route: "url", topConfidence: ranked[0].prob)
            }
        }

        // 4. Personal profile fact value picker.
        // Local System One encoders (e.g. Laya) must explicitly classify the field as `personal_fact`
        // so screen mentions of the user's name/email never hijack chat or prose boxes.
        if let profileAnswer = response.answers["pick_profile"],
           (!localCalibration || (route == "personal_fact" && routeConfidence >= 0.55)) {
            let noneProb = profileAnswer.probabilities?[noneOption] ?? (profileAnswer.choice == noneOption ? (profileAnswer.confidence ?? 1) : 0)
            let minTop = route == "personal_fact" ? 0.35 : 0.60
            let ranked = topChoices(
                answer: profileAnswer,
                optionMap: built.profileOptionMap,
                minTopProbability: minTop,
                minSecondaryProbability: 0.05,
                limit: limit
            )
            if !ranked.isEmpty, noneProb < 0.5 {
                return .instant(suggestions: ranked.map(\.value), route: "personal_fact", topConfidence: ranked[0].prob)
            }
        }

        // 5. High-confidence previously accepted value picker (for non-writing fields).
        if route != "chat_reply", route != "prose",
           let recentAnswer = response.answers["pick_recent"] {
            let noneProb = recentAnswer.probabilities?[noneOption] ?? (recentAnswer.choice == noneOption ? (recentAnswer.confidence ?? 1) : 0)
            let ranked = topChoices(
                answer: recentAnswer,
                optionMap: built.recentOptionMap,
                minTopProbability: 0.65,
                minSecondaryProbability: 0.10,
                limit: limit
            )
            if !ranked.isEmpty, noneProb < 0.35 {
                return .instant(suggestions: ranked.map(\.value), route: "recent", topConfidence: ranked[0].prob)
            }
        }

        // 6. Reply gate: don't pay for a writer draft in a chat box if nobody is waiting on a reply
        // and the user hasn't started typing. Local Laya's noul curve sits tighter around 0.45–0.70.
        let replySuppressThreshold = localCalibration ? 0.50 : 0.25
        if route == "chat_reply",
           input.textBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let needsReply = response.answers["needs_reply"]?.noul,
           needsReply < replySuppressThreshold {
            return .suppress(reason: "no_pending_reply(\(String(format: "%.2f", needsReply)))")
        }

        // 7. Everything else (chat replies, prose, code, or missing profile fact) goes to Claude.
        return .delegateToWriter(route: route)
    }

    private static func decideFromSlot(
        _ slotAnswer: JevAnswer,
        input: JevInput,
        limit: Int
    ) -> JevRouteOutcome {
        let slot = slotAnswer.choice ?? "other"
        let conf = slotAnswer.confidence ?? slotAnswer.probabilities?[slot] ?? 0
        let secretProb = slotAnswer.probabilities?["secret"] ?? (slot == "secret" ? conf : 0)

        if slot == "secret" || secretProb >= 0.35 {
            return .suppress(reason: "secret(\(String(format: "%.2f", secretProb)))")
        }

        if (slot == "url" && conf >= 0.50) || input.inBrowserChrome {
            var seen = Set<String>()
            var urls: [String] = []
            for candidate in input.urlCandidates {
                guard let suffix = CandidateMatcher.insertableSuffix(candidate: candidate.value, textBefore: input.textBefore, isURL: true) else {
                    continue
                }
                if seen.insert(suffix.lowercased()).inserted {
                    urls.append(suffix)
                    if urls.count >= limit { break }
                }
            }
            if !urls.isEmpty {
                return .instant(suggestions: urls, route: "url", topConfidence: max(conf, 0.5))
            }
            return .delegateToWriter(route: "url")
        }

        if slot != "other", conf >= 0.55 {
            let matches = matchProfileSlot(slot, input: input, limit: limit)
            if !matches.isEmpty {
                return .instant(suggestions: matches, route: slot, topConfidence: conf)
            }
            return .delegateToWriter(route: "personal_fact")
        }

        return .delegateToWriter(route: "prose")
    }

    /// Tells an address from a social handle such as "@name".
    private static func isEmailAddress(_ value: String) -> Bool {
        value.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
    }

    private static func matchProfileSlot(_ slot: String, input: JevInput, limit: Int) -> [String] {
        let fieldHint = (Array(input.descriptors.values) + [input.windowTitle]).joined(separator: " ").lowercased()
        let prefersWork = fieldHint.contains("work") || fieldHint.contains("company") || fieldHint.contains("business") || fieldHint.contains("organization")

        let scored: [(value: String, priority: Int)] = input.profileCandidates.compactMap { candidate in
            let lbl = candidate.label.lowercased()
            let priority: Int?
            switch slot {
            case "first_name":
                priority = (lbl == "first name" || lbl == "given name") ? 10 : nil
            case "last_name":
                priority = (lbl == "last name" || lbl == "family name" || lbl == "surname") ? 10 : nil
            case "full_name":
                priority = (lbl == "full name" || lbl == "name") ? 10 : nil
            case "email":
                guard lbl.contains("email") || lbl.contains("e-mail") || isEmailAddress(candidate.value) else { return nil }
                if prefersWork && (lbl.contains("work") || lbl.contains("current")) {
                    priority = 20
                } else if lbl.contains("current") {
                    priority = 15
                } else if lbl.contains("home") || lbl.contains("personal") {
                    priority = 12
                } else if lbl.contains("work") {
                    priority = 10
                } else {
                    priority = 5
                }
            case "phone":
                priority = (lbl.contains("phone") || lbl.contains("mobile") || lbl.contains("cell")) ? 10 : nil
            case "street_address":
                if lbl.contains("street") { priority = 15 }
                else if lbl.hasPrefix("address") && !lbl.contains("city") && !lbl.contains("state") && !lbl.contains("postal") && !lbl.contains("country") { priority = 5 }
                else { priority = nil }
            case "city":
                priority = lbl.contains("city") ? 10 : nil
            case "state":
                priority = (lbl.contains("state") && !lbl.contains("united states")) ? 10 : nil
            case "postal_code":
                priority = (lbl.contains("postal") || lbl.contains("zip")) ? 10 : nil
            default:
                priority = nil
            }
            guard let priority,
                  let suffix = CandidateMatcher.insertableSuffix(candidate: candidate.value, textBefore: input.textBefore, isURL: false) else {
                return nil
            }
            return (suffix, priority)
        }

        let ordered = scored.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.priority != rhs.element.priority { return lhs.element.priority > rhs.element.priority }
                return lhs.offset < rhs.offset
            }
            .map(\.element.value)

        var seen = Set<String>()
        var out: [String] = []
        for value in ordered {
            if seen.insert(value.lowercased()).inserted {
                out.append(value)
                if out.count >= limit { break }
            }
        }
        return out
    }

    private static func topChoices(
        answer: JevAnswer,
        optionMap: [String: String],
        minTopProbability: Double,
        minSecondaryProbability: Double,
        limit: Int
    ) -> [(value: String, prob: Double)] {
        var scored: [(key: String, prob: Double)] = []
        if let probs = answer.probabilities, !probs.isEmpty {
            scored = probs
                .filter { $0.key != noneOption && optionMap[$0.key] != nil }
                .map { ($0.key, $0.value) }
                .sorted { lhs, rhs in
                    if lhs.prob != rhs.prob { return lhs.prob > rhs.prob }
                    return lhs.key < rhs.key
                }
        } else if let choice = answer.choice, choice != noneOption, optionMap[choice] != nil {
            scored = [(choice, answer.confidence ?? 0)]
        }

        guard let first = scored.first, first.prob >= minTopProbability else {
            return []
        }

        var seen = Set<String>()
        var result: [(value: String, prob: Double)] = []
        for (idx, item) in scored.enumerated() {
            let threshold = idx == 0 ? minTopProbability : minSecondaryProbability
            guard item.prob >= threshold, let value = optionMap[item.key] else { continue }
            if seen.insert(value).inserted {
                result.append((value, item.prob))
                if result.count >= limit { break }
            }
        }
        return result
    }

    private static func looksLikeURLField(_ input: JevInput) -> Bool {
        let haystack = ([input.role] + Array(input.descriptors.values))
            .joined(separator: " ")
            .lowercased()
        let urlTerms = ["url", "website", "address bar", "homepage", "domain", "link"]
        return urlTerms.contains { haystack.contains($0) }
    }
}

public enum JevClientError: Error, CustomStringConvertible {
    case invalidRequest
    case httpError(Int, String)
    case unreadableResponse
    case transport(Error)

    public var description: String {
        switch self {
        case .invalidRequest: return "Failed to encode Jev request"
        case .httpError(let code, let msg): return "Jev HTTP \(code): \(msg)"
        case .unreadableResponse: return "Unreadable Jev response"
        case .transport(let err): return err.localizedDescription
        }
    }
}

public struct JevCallResult: Sendable {
    public var response: JevResponse
    public var outcome: JevRouteOutcome
    public var rawResponseData: Data
    public var elapsedMs: Int
}

/// Calls the Jev decision endpoint. Cancel by cancelling the calling Task.
public struct JevClient: Sendable {
    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    public func evaluate(
        input: JevInput,
        endpoint: JevEndpoint,
        maxSuggestions: Int,
        timeout: TimeInterval = 2.5
    ) async throws -> JevCallResult {
        let built = JevRouter.buildRequest(input: input, model: endpoint.model, compact: endpoint.providerName == "local")
        guard let bodyData = try? JSONSerialization.data(withJSONObject: built.body) else {
            throw JevClientError.invalidRequest
        }

        var req = URLRequest(url: endpoint.url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        if let apiKey = endpoint.apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyData

        let started = Date()
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(req)
        } catch is CancellationError {
            throw CancellationError()
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        } catch {
            throw JevClientError.transport(error)
        }
        let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
        if response.statusCode >= 400 {
            let msg = String(data: data.prefix(300), encoding: .utf8) ?? "HTTP \(response.statusCode)"
            throw JevClientError.httpError(response.statusCode, msg)
        }
        guard let decoded = try? JSONDecoder().decode(JevResponse.self, from: data) else {
            throw JevClientError.unreadableResponse
        }
        let outcome = JevRouter.decide(
            response: decoded,
            built: built,
            input: input,
            maxSuggestions: maxSuggestions,
            localCalibration: endpoint.providerName == "local"
        )
        return JevCallResult(response: decoded, outcome: outcome, rawResponseData: data, elapsedMs: elapsedMs)
    }
}
