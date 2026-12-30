import Foundation
import PrefillBridge
import XCTest

final class JevRouterTests: XCTestCase {
    func testProfileParserExtractsFactsDerivesFullNameAndSplitsAddress() {
        let md = """
        # About Me
        First name: Grace
        Last name: Hopper
        Email (home): grace@example.com
        Phone (mobile): 555-123-4567
        Address (home): 123 Market St, San Francisco, CA 94105, United States
        Company: Hopper Labs
        Empty field:
        """
        let facts = ProfileParser.parse(md)
        let values = facts.map(\.value)

        XCTAssertTrue(values.contains("Grace Hopper"))
        XCTAssertTrue(values.contains("Grace"))
        XCTAssertTrue(values.contains("Hopper"))
        XCTAssertTrue(values.contains("grace@example.com"))
        XCTAssertTrue(values.contains("123 Market St"))
        XCTAssertTrue(values.contains("San Francisco"))
        XCTAssertTrue(values.contains("CA"))
        XCTAssertTrue(values.contains("94105"))
        XCTAssertTrue(values.contains("United States"))
        XCTAssertTrue(values.contains("Hopper Labs"))
    }

    func testCandidateMatcherHandlesPrefixesURLsAndCompleteValues() {
        XCTAssertEqual(CandidateMatcher.insertableSuffix(candidate: "Grace", textBefore: ""), "Grace")
        XCTAssertEqual(CandidateMatcher.insertableSuffix(candidate: "Grace", textBefore: "Gra"), "ce")
        XCTAssertEqual(CandidateMatcher.insertableSuffix(candidate: "Grace", textBefore: "gra"), "ce")
        XCTAssertNil(CandidateMatcher.insertableSuffix(candidate: "Grace", textBefore: "Grace"))
        XCTAssertNil(CandidateMatcher.insertableSuffix(candidate: "Grace", textBefore: "Bob"))

        XCTAssertEqual(CandidateMatcher.insertableSuffix(candidate: "facebook.com", textBefore: "fac", isURL: true), "ebook.com")
        XCTAssertEqual(CandidateMatcher.insertableSuffix(candidate: "facebook.com", textBefore: "https://fac", isURL: true), "ebook.com")
        XCTAssertEqual(CandidateMatcher.insertableSuffix(candidate: "https://github.com/hopper", textBefore: "git", isURL: true), "hub.com/hopper")
    }

    func testJevRouterReturnsTopRankedProfileSuggestionsInstantly() {
        let input = JevInput(
            appName: "Chrome",
            bundleID: "com.google.Chrome",
            role: "AXTextField",
            descriptors: ["label": "First name"],
            profileCandidates: [
                ProfileCandidate(label: "Full name", value: "Grace Hopper"),
                ProfileCandidate(label: "First name", value: "Grace"),
                ProfileCandidate(label: "Nickname", value: "Gracie"),
                ProfileCandidate(label: "Last name", value: "Hopper"),
            ]
        )
        let built = JevRouter.buildRequest(input: input, model: "jev-1.13.0")
        let response = JevResponse(
            model: "jev-1.13.0",
            answers: [
                "route": JevAnswer(type: "choice", choice: "personal_fact", confidence: 0.96, probabilities: ["personal_fact": 0.96, "prose": 0.04]),
                "pick_profile": JevAnswer(
                    type: "choice",
                    choice: "p_1",
                    confidence: 0.84,
                    probabilities: ["p_1": 0.84, "p_2": 0.09, "p_0": 0.06, JevRouter.noneOption: 0.01]
                ),
            ]
        )

        let outcome = JevRouter.decide(response: response, built: built, input: input, maxSuggestions: 3)
        XCTAssertEqual(outcome, .instant(suggestions: ["Grace", "Gracie", "Grace Hopper"], route: "personal_fact", topConfidence: 0.84))
    }

    func testJevRouterReturnsTopRankedURLsInBrowserChrome() {
        let input = JevInput(
            appName: "Chrome",
            bundleID: "com.google.Chrome",
            role: "AXTextField",
            inBrowserChrome: true,
            urlCandidates: [
                URLCandidate(value: "facebook.com", score: 500),
                URLCandidate(value: "github.com", score: 400),
                URLCandidate(value: "mail.google.com", score: 300),
            ]
        )
        let built = JevRouter.buildRequest(input: input, model: "jev-1.13.0")
        let response = JevResponse(
            model: "jev-1.13.0",
            answers: [
                "route": JevAnswer(type: "choice", choice: "url", confidence: 0.92),
                "pick_url": JevAnswer(
                    type: "choice",
                    choice: "u_0",
                    confidence: 0.45,
                    probabilities: ["u_0": 0.45, "u_1": 0.30, "u_2": 0.15, JevRouter.noneOption: 0.10]
                ),
            ]
        )

        let outcome = JevRouter.decide(response: response, built: built, input: input, maxSuggestions: 3)
        XCTAssertEqual(outcome, .instant(suggestions: ["facebook.com", "github.com", "mail.google.com"], route: "url", topConfidence: 0.45))
    }

    func testJevRouterGatesChatRepliesAndDelegatesWhenReplyNeeded() {
        let input = JevInput(
            appName: "Slack",
            bundleID: "com.tinyspeck.slackmacgap",
            role: "AXTextArea",
            screenBefore: "Alex: Are we still on for 3pm?"
        )
        let built = JevRouter.buildRequest(input: input, model: "jev-1.13.0")

        let replyNeeded = JevResponse(answers: [
            "route": JevAnswer(choice: "chat_reply", confidence: 0.91),
            "needs_reply": JevAnswer(noul: 0.88),
        ])
        XCTAssertEqual(JevRouter.decide(response: replyNeeded, built: built, input: input), .delegateToWriter(route: "chat_reply"))

        let noReplyNeeded = JevResponse(answers: [
            "route": JevAnswer(choice: "chat_reply", confidence: 0.91),
            "needs_reply": JevAnswer(noul: 0.10),
        ])
        XCTAssertEqual(JevRouter.decide(response: noReplyNeeded, built: built, input: input), .suppress(reason: "no_pending_reply(0.10)"))

        // Local Laya calibration suppresses borderline 0.46 scores while passing 0.68 through.
        let localBorderline = JevResponse(answers: [
            "route": JevAnswer(choice: "chat_reply", confidence: 0.47),
            "needs_reply": JevAnswer(noul: 0.46),
        ])
        XCTAssertEqual(JevRouter.decide(response: localBorderline, built: built, input: input, localCalibration: false), .delegateToWriter(route: "chat_reply"))
        XCTAssertEqual(JevRouter.decide(response: localBorderline, built: built, input: input, localCalibration: true), .suppress(reason: "no_pending_reply(0.46)"))

        // If user already started typing, still delegate to writer even if needs_reply is low.
        var typingInput = input
        typingInput.textBefore = "Hey Alex, "
        XCTAssertEqual(JevRouter.decide(response: noReplyNeeded, built: built, input: typingInput), .delegateToWriter(route: "chat_reply"))
    }

    func testJevRouterSuppressesSecretsAndDelegatesMissingProfileFacts() {
        let input = JevInput(
            appName: "Chrome",
            bundleID: "com.google.Chrome",
            role: "AXTextField",
            descriptors: ["placeholder": "One-time code"],
            profileCandidates: [ProfileCandidate(label: "First name", value: "Grace")]
        )
        let built = JevRouter.buildRequest(input: input, model: "jev-1.13.0")

        let secretResponse = JevResponse(answers: [
            "route": JevAnswer(choice: "secret", confidence: 0.95, probabilities: ["secret": 0.95]),
            "pick_profile": JevAnswer(choice: "p_0", confidence: 0.9, probabilities: ["p_0": 0.9]),
        ])
        XCTAssertEqual(JevRouter.decide(response: secretResponse, built: built, input: input), .suppress(reason: "secret(0.95)"))

        let missingFactResponse = JevResponse(answers: [
            "route": JevAnswer(choice: "personal_fact", confidence: 0.88),
            "pick_profile": JevAnswer(choice: JevRouter.noneOption, confidence: 0.92, probabilities: [JevRouter.noneOption: 0.92, "p_0": 0.08]),
        ])
        XCTAssertEqual(JevRouter.decide(response: missingFactResponse, built: built, input: input), .delegateToWriter(route: "personal_fact"))

        // Local Laya must NOT hijack a non-personal_fact route with a profile value.
        let hijackedChat = JevResponse(answers: [
            "route": JevAnswer(choice: "code_or_command", confidence: 0.55),
            "pick_profile": JevAnswer(choice: "p_0", confidence: 0.85, probabilities: ["p_0": 0.85, JevRouter.noneOption: 0.15]),
        ])
        XCTAssertEqual(JevRouter.decide(response: hijackedChat, built: built, input: input, localCalibration: true), .delegateToWriter(route: "code_or_command"))
    }

    func testEndpointResolutionPrefersTypeSafeOverOpenRouter() {
        let direct = JevEndpoint.resolve(
            typesafeApiKey: "ts_test",
            openrouterApiKey: "or_test"
        )
        XCTAssertEqual(direct?.providerName, "typesafe")
        XCTAssertEqual(direct?.url.absoluteString, "https://api.typesafe.ai/v1/systemone")
        XCTAssertEqual(direct?.model, "jev-1.13.0")

        let openRouter = JevEndpoint.resolve(
            typesafeApiKey: nil,
            openrouterApiKey: "or_test",
            environment: [:]
        )
        XCTAssertEqual(openRouter?.providerName, "openrouter")
        XCTAssertEqual(openRouter?.url.absoluteString, "https://openrouter.ai/api/alpha/decisions")
        XCTAssertEqual(openRouter?.model, "typesafe/jev-1.13")

        let local = JevEndpoint.resolve(
            typesafeApiKey: nil,
            openrouterApiKey: nil,
            modelOverride: nil,
            baseURLOverride: "http://127.0.0.1:8081/",
            environment: [:]
        )
        XCTAssertEqual(local?.providerName, "local")
        XCTAssertEqual(local?.url.absoluteString, "http://127.0.0.1:8081/v1/systemone")
        XCTAssertEqual(local?.model, "laya")
        XCTAssertNil(local?.apiKey)

        let compactBuilt = JevRouter.buildRequest(
            input: JevInput(
                appName: "Chrome",
                bundleID: "com.google.Chrome",
                windowTitle: "Sign up",
                role: "AXTextField",
                descriptors: ["label": "Work email", "classes": "form-input"],
                profileCandidates: [ProfileCandidate(label: "Email (work, current)", value: "grace@work.com")]
            ),
            model: "laya",
            compact: true
        )
        let compactState = compactBuilt.body["state"] as? String
        XCTAssertNotNil(compactState)
        XCTAssertTrue(compactState?.contains("App: Chrome") == true)
        XCTAssertTrue(compactState?.contains("Field label: Work email") == true)
        XCTAssertFalse(compactState?.contains("form-input") == true)
        XCTAssertFalse(compactState?.contains("AXTextField") == true)

        // Slot-based local Jev decision: prioritizes work/current email, returns instant URLs, suppresses secrets, delegates "other".
        let emailInput = JevInput(
            appName: "Chrome",
            bundleID: "com.google.Chrome",
            descriptors: ["label": "Work email"],
            profileCandidates: [
                ProfileCandidate(label: "Full name", value: "Grace Hopper"),
                ProfileCandidate(label: "Twitter", value: "@grace"),
                ProfileCandidate(label: "Email (home)", value: "grace@home.com"),
                ProfileCandidate(label: "Email (work, current)", value: "grace@work.com"),
            ]
        )
        let emailResp = JevResponse(answers: ["slot": JevAnswer(type: "choice", choice: "email", confidence: 0.99, probabilities: ["email": 0.99])])
        XCTAssertEqual(
            JevRouter.decide(response: emailResp, built: compactBuilt, input: emailInput, maxSuggestions: 3, localCalibration: true),
            .instant(suggestions: ["grace@work.com", "grace@home.com"], route: "email", topConfidence: 0.99)
        )

        let urlInput = JevInput(
            appName: "Chrome",
            bundleID: "com.google.Chrome",
            inBrowserChrome: true,
            urlCandidates: [
                URLCandidate(value: "github.com", score: 500),
                URLCandidate(value: "x.com", score: 400),
                URLCandidate(value: "linear.app", score: 300),
            ]
        )
        let urlResp = JevResponse(answers: ["slot": JevAnswer(type: "choice", choice: "url", confidence: 0.96, probabilities: ["url": 0.96])])
        XCTAssertEqual(
            JevRouter.decide(response: urlResp, built: compactBuilt, input: urlInput, maxSuggestions: 3, localCalibration: true),
            .instant(suggestions: ["github.com", "x.com", "linear.app"], route: "url", topConfidence: 0.96)
        )

        let secretResp = JevResponse(answers: ["slot": JevAnswer(type: "choice", choice: "secret", confidence: 0.92, probabilities: ["secret": 0.92])])
        XCTAssertEqual(
            JevRouter.decide(response: secretResp, built: compactBuilt, input: emailInput, maxSuggestions: 3, localCalibration: true),
            .suppress(reason: "secret(0.92)")
        )

        let otherResp = JevResponse(answers: ["slot": JevAnswer(type: "choice", choice: "other", confidence: 0.80, probabilities: ["other": 0.80])])
        XCTAssertEqual(
            JevRouter.decide(response: otherResp, built: compactBuilt, input: emailInput, maxSuggestions: 3, localCalibration: true),
            .delegateToWriter(route: "prose")
        )
    }
}
