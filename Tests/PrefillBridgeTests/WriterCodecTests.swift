import Foundation
import PrefillBridge
import XCTest

final class WriterCodecTests: XCTestCase {
    func testBuildUserPromptIncludesContextStreamHistoryAndVisionNote() {
        let input = WriterInput(
            appName: "T3 Code",
            bundleID: "com.t3tools.t3code",
            windowTitle: "Prefill",
            pageURL: nil,
            role: "AXTextArea",
            descriptors: ["placeholder": "Ask anything..."],
            inBrowserChrome: false,
            textBefore: "",
            textAfter: "",
            screenBefore: "31 tests passed",
            screenAfter: "",
            recentStream: "[0m ago] Chrome (github.com): PR #42",
            browserHistoryTop: "",
            browserHistoryTyped: "",
            recentAccepted: [(field: "prompt", text: "ship it")],
            attachedImageJPEG: Data([0xFF, 0xD8, 0xFF]),
            attachedImageNote: "The user drew red annotations on this screenshot.",
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let prompt = WriterCodec.buildUserPrompt(input, count: 3)
        XCTAssertTrue(prompt.contains("<app>T3 Code (com.t3tools.t3code)</app>"))
        XCTAssertTrue(prompt.contains("<window_title>Prefill</window_title>"))
        XCTAssertTrue(prompt.contains("placeholder=\"Ask anything...\""))
        XCTAssertTrue(prompt.contains("<recent_stream>"))
        XCTAssertTrue(prompt.contains("<previously_accepted_in_this_app>"))
        XCTAssertTrue(prompt.contains("<attached_screenshot>The user drew red annotations"))
        XCTAssertTrue(prompt.contains("Return up to 3 suggestions."))
    }

    func testBuildAnthropicBodyEncodesPromptCacheAndBase64VisionBlock() throws {
        let fakeJPEG = Data([0x01, 0x02, 0x03, 0x04])
        let body = WriterCodec.buildAnthropicBody(
            model: "claude-opus-5-5",
            effort: "low",
            notes: "Name: Grace",
            userText: "Suggest a caption",
            imageJPEG: fakeJPEG
        )

        let system = try XCTUnwrap(body["system"] as? [[String: Any]])
        XCTAssertEqual((system.first?["cache_control"] as? [String: String])?["type"], "ephemeral")

        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content[0]["type"] as? String, "image")
        let source = try XCTUnwrap(content[0]["source"] as? [String: String])
        XCTAssertEqual(source["media_type"], "image/jpeg")
        XCTAssertEqual(source["data"], fakeJPEG.base64EncodedString())
        XCTAssertEqual(content[1]["type"] as? String, "text")
    }

    func testBuildOpenAIBodyEncodesImageURLDataURI() throws {
        let fakeJPEG = Data([0xAA, 0xBB])
        let body = WriterCodec.buildOpenAIBody(
            model: "gpt-4o-mini",
            notes: "Notes",
            userText: "Describe",
            imageJPEG: fakeJPEG
        )
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let userContent = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(userContent[0]["type"] as? String, "image_url")
        let imgObj = try XCTUnwrap(userContent[0]["image_url"] as? [String: String])
        XCTAssertEqual(imgObj["url"], "data:image/jpeg;base64,\(fakeJPEG.base64EncodedString())")
    }

    func testParsesAnthropicAndOpenAIResponsesStripsFencesHandlesRefusalAndErrors() throws {
        // Anthropic fenced JSON with duplicate & blank entries
        let fencedPayload: [String: Any] = [
            "content": [
                ["type": "text", "text": "```json\n{\"suggestions\": [\"fix the pill alignment\", \"\", \"fix the pill alignment\", \"tighten left padding\"]}\n```"]
            ]
        ]
        let fencedData = try JSONSerialization.data(withJSONObject: fencedPayload)
        let parsed = WriterCodec.parseAnthropicResponse(data: fencedData, statusCode: 200)
        XCTAssertEqual(parsed, .success(["fix the pill alignment", "tighten left padding"]))

        // Anthropic refusal returns clean empty array
        let refusalData = try JSONSerialization.data(withJSONObject: ["stop_reason": "refusal", "content": []])
        XCTAssertEqual(WriterCodec.parseAnthropicResponse(data: refusalData, statusCode: 200), .success([]))

        // HTTP 429 error preserves error message
        let errData = try JSONSerialization.data(withJSONObject: ["error": ["message": "rate limited"]])
        XCTAssertEqual(
            WriterCodec.parseAnthropicResponse(data: errData, statusCode: 429),
            .failure(.httpError(status: 429, message: "rate limited"))
        )

        // OpenAI response
        let openAIData = try JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["content": "{\"suggestions\": [\"Sounds good!\"]}"]]]
        ])
        XCTAssertEqual(WriterCodec.parseOpenAIResponse(data: openAIData, statusCode: 200), .success(["Sounds good!"]))
    }

    func testLocalOpenAIHardeningDynamicNotesMaxTokensJSONModeAndThinkStripping() throws {
        let body = WriterCodec.buildOpenAIBody(
            model: "inkling-2-mini",
            notes: "Stable profile",
            dynamicNotes: "Project X context",
            userText: "Reply to Alex",
            jsonMode: false
        )
        XCTAssertEqual(body["max_tokens"] as? Int, 1200)
        XCTAssertNil(body["response_format"])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertTrue((messages[0]["content"] as? String)?.contains("Stable profile") == true)
        XCTAssertFalse((messages[0]["content"] as? String)?.contains("Project X context") == true)
        let userContent = try XCTUnwrap(messages[1]["content"] as? String)
        XCTAssertTrue(userContent.contains("<relevant_notes>\nProject X context\n</relevant_notes>"))
        XCTAssertTrue(userContent.contains("Reply to Alex"))

        // Reasoning <think> block + preamble around JSON
        let thinkPayload: [String: Any] = [
            "choices": [[
                "message": [
                    "content": "<think>\nUser wants a short casual reply.\n</think>\nSure, here it is:\n```json\n{\"suggestions\": [\"sounds good, see you at 3\", \"works for me!\"]}\n```"
                ]
            ]]
        ]
        let thinkData = try JSONSerialization.data(withJSONObject: thinkPayload)
        XCTAssertEqual(
            WriterCodec.parseOpenAIResponse(data: thinkData, statusCode: 200),
            .success(["sounds good, see you at 3", "works for me!"])
        )
    }

    func testSSELineParsingAndIncrementalCompletedSuggestionsExtraction() {
        // Anthropic SSE lines
        XCTAssertEqual(
            WriterCodec.parseSSELine(#"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"{\"suggestions\":[\"Yes"}}"#, anthropic: true),
            .text("{\"suggestions\":[\"Yes")
        )
        XCTAssertEqual(WriterCodec.parseSSELine(#"data: {"type":"message_stop"}"#, anthropic: true), .done)
        XCTAssertEqual(
            WriterCodec.parseSSELine(#"data: {"type":"error","error":{"message":"overloaded"}}"#, anthropic: true),
            .error("overloaded")
        )

        // OpenAI SSE lines
        XCTAssertEqual(
            WriterCodec.parseSSELine(#"data: {"choices":[{"delta":{"content":"hello"}}]}"#, anthropic: false),
            .text("hello")
        )
        XCTAssertEqual(WriterCodec.parseSSELine("data: [DONE]", anthropic: false), .done)

        // Incremental JSON array extraction: returns nothing mid-string, emits #1 as soon as closing quote arrives.
        XCTAssertEqual(WriterCodec.extractCompletedSuggestions(fromPartialJSON: #"{"suggestions":["Sounds good"#), [])
        XCTAssertEqual(
            WriterCodec.extractCompletedSuggestions(fromPartialJSON: #"{"suggestions":["Sounds good!""#),
            ["Sounds good!"]
        )
        XCTAssertEqual(
            WriterCodec.extractCompletedSuggestions(fromPartialJSON: #"{"suggestions":["He said \"yes\"\nfor sure", "Let's do it"#),
            ["He said \"yes\"\nfor sure"]
        )
        XCTAssertEqual(
            WriterCodec.extractCompletedSuggestions(fromPartialJSON: #"{"suggestions":["One", "Two", "One"]}"#),
            ["One", "Two"]
        )
        // Defers extraction while inside an unclosed <think> block, then extracts after </think>.
        XCTAssertEqual(
            WriterCodec.extractCompletedSuggestions(fromPartialJSON: #"<think>{"suggestions":["draft"]}"#),
            []
        )
        XCTAssertEqual(
            WriterCodec.extractCompletedSuggestions(fromPartialJSON: #"<think>thinking</think>{"suggestions":["Final!"]"#),
            ["Final!"]
        )
    }

    func testPrewarmFieldSelectionEnforcesMailInboxPrivacyAndTerminalGuards() {
        // Apple Mail All Inboxes is suppressed
        XCTAssertNil(PrewarmCache.selectFieldToPrewarm(
            bundleID: "com.apple.mail",
            windowTitle: "All Inboxes — 42 messages",
            url: nil,
            text: "Subject: Q4 Plan",
            fields: []
        ))

        // Incognito Chrome window is blacked out
        XCTAssertNil(PrewarmCache.selectFieldToPrewarm(
            bundleID: "com.google.Chrome",
            windowTitle: "Claude — Incognito",
            url: "https://claude.ai/new",
            text: "Hello",
            fields: [DiscoveredField(role: "AXTextArea", label: "Prompt", cocoaRect: CGRect(x: 0, y: 0, width: 400, height: 80), isEmpty: true)]
        ))

        // T3 Code picks its discovered empty compose box
        let compose = DiscoveredField(role: "AXTextArea", label: "Message", placeholder: "Ask anything...", cocoaRect: CGRect(x: 100, y: 100, width: 600, height: 60), isEmpty: true)
        let search = DiscoveredField(role: "AXSearchField", label: "Search threads", cocoaRect: CGRect(x: 10, y: 800, width: 200, height: 30), isEmpty: true)
        let picked = PrewarmCache.selectFieldToPrewarm(
            bundleID: "com.t3tools.t3code",
            windowTitle: "Prefill",
            url: nil,
            text: "Build complete",
            fields: [search, compose]
        )
        XCTAssertEqual(picked, compose)

        // Sensitive field label centralized guard
        XCTAssertTrue(FieldClassifier.isSensitiveFieldLabel("Enter 2FA verification code"))
        XCTAssertTrue(FieldClassifier.isSensitiveFieldLabel("Card CVV"))
        XCTAssertTrue(FieldClassifier.isSensitiveFieldLabel("Digit 1 of 4"))
        XCTAssertTrue(FieldClassifier.isSensitiveFieldLabel("Digit 6 of 6"))
        XCTAssertTrue(FieldClassifier.isSensitiveFieldLabel("One-time passcode"))
        XCTAssertFalse(FieldClassifier.isSensitiveFieldLabel("Message #general"))
    }
}
