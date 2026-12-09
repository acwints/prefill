import Foundation
import PrefillBridge
import XCTest

/// Records requests and replies with a canned response.
private final class StubTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    let status: Int
    let body: Data

    init(status: Int = 200, json: Any) {
        self.status = status
        self.body = try! JSONSerialization.data(withJSONObject: json)
    }

    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _requests }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock(); _requests.append(request); lock.unlock()
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private func bodyJSON(_ r: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data())) as? [String: Any] ?? [:]
}

final class ProviderResolverTests: XCTestCase {
    func testAnthropicUsesConfigKeyThenEnvironment() {
        var c = Config()
        c.apiKey = "sk-config"
        XCTAssertEqual(try ProviderResolver.resolve(c, environment: ["ANTHROPIC_API_KEY": "sk-env"]).get().apiKey, "sk-config")
        c.apiKey = "  "
        let e = try? ProviderResolver.resolve(c, environment: ["ANTHROPIC_API_KEY": "sk-env"]).get()
        XCTAssertEqual(e?.apiKey, "sk-env")
        XCTAssertEqual(e?.kind, .anthropic)
        XCTAssertEqual(e?.model, c.model)
        XCTAssertEqual(ProviderResolver.resolve(c, environment: [:]), .failure(.missingKey(.anthropic)))
    }

    func testOpenRouterEmptyConfigKeyFallsBackToEnvironment() {
        var c = Config()
        c.writerProvider = "OpenRouter"
        c.openrouterApiKey = ""
        let e = try? ProviderResolver.resolve(c, environment: ["OPENROUTER_API_KEY": "or-env"]).get()
        XCTAssertEqual(e?.apiKey, "or-env")
        XCTAssertEqual(e?.url.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(ProviderResolver.resolve(c, environment: [:]), .failure(.missingKey(.openrouter)))
    }

    func testOpenAICompatibleDefaultsAndOptionalKey() {
        var c = Config()
        c.writerProvider = "openai"
        c.openaiBaseURL = "http://localhost:1234/v1/ "
        c.openaiModel = ""
        let e = try? ProviderResolver.resolve(c, environment: [:]).get()
        XCTAssertEqual(e?.url.absoluteString, "http://localhost:1234/v1/chat/completions")
        XCTAssertEqual(e?.model, ProviderResolver.defaultOpenAIModel)
        XCTAssertNil(e?.apiKey)

        let override = try? ProviderResolver.resolve(c, modelOverride: "inkling-2-mini", environment: [:]).get()
        XCTAssertEqual(override?.model, "inkling-2-mini")

        c.openaiBaseURL = ""
        XCTAssertEqual(try? ProviderResolver.resolve(c, environment: [:]).get().url.absoluteString, "http://localhost:11434/v1/chat/completions")
        c.openaiBaseURL = "ftp://example.com"
        XCTAssertEqual(ProviderResolver.resolve(c, environment: [:]), .failure(.invalidBaseURL))
    }

    func testUnknownProviderMeansAnthropic() {
        XCTAssertEqual(ProviderKind(setting: "something"), .anthropic)
        XCTAssertEqual(ProviderKind(setting: "OPENAI"), .openai)
    }
}

final class LLMClientTests: XCTestCase {
    private let anthropic = ProviderEndpoint(kind: .anthropic, url: ProviderResolver.anthropicURL, apiKey: "sk", model: "claude-opus-5-5")
    private let openrouter = ProviderEndpoint(kind: .openrouter, url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, apiKey: "or", model: "m")
    private let local = ProviderEndpoint(kind: .openai, url: URL(string: "http://localhost:11434/v1/chat/completions")!, apiKey: nil, model: "llama3.2")

    func testAnthropicRequestShape() {
        let r = LLMClient.makeRequest(endpoint: anthropic, body: ["model": "claude-opus-5-5"], timeout: 30)
        XCTAssertEqual(r.url, ProviderResolver.anthropicURL)
        XCTAssertEqual(r.value(forHTTPHeaderField: "x-api-key"), "sk")
        XCTAssertEqual(r.value(forHTTPHeaderField: "anthropic-version"), LLMClient.anthropicVersion)
        XCTAssertEqual(r.value(forHTTPHeaderField: "anthropic-beta"), LLMClient.fallbackBeta)
        XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(bodyJSON(r)["fallbacks"] as? String, "default")
        XCTAssertEqual(r.timeoutInterval, 30)
    }

    func testAnthropicModelWithoutFallbackSupport() {
        var e = anthropic
        e.model = "claude-haiku-5-5"
        let r = LLMClient.makeRequest(endpoint: e, body: [:], timeout: 5)
        XCTAssertNil(r.value(forHTTPHeaderField: "anthropic-beta"))
        XCTAssertNil(bodyJSON(r)["fallbacks"])
    }

    func testOpenAICompatibleAuth() {
        XCTAssertEqual(LLMClient.makeRequest(endpoint: openrouter, body: [:], timeout: 5).value(forHTTPHeaderField: "Authorization"), "Bearer or")
        let r = LLMClient.makeRequest(endpoint: local, body: [:], timeout: 5)
        XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(r.value(forHTTPHeaderField: "x-api-key"))
    }

    func testCompleteAnthropicStructuredOutput() async throws {
        let stub = StubTransport(json: ["content": [["type": "text", "text": "{\"files\":[]}"]]])
        let text = try await LLMClient(transport: stub).complete(
            endpoint: anthropic, system: "sys", user: "hi", maxTokens: 100, effort: "medium",
            jsonSchema: ["type": "object"], timeout: 10
        )
        XCTAssertEqual(text, "{\"files\":[]}")
        let body = bodyJSON(stub.requests[0])
        XCTAssertEqual(body["system"] as? String, "sys")
        let output = body["output_config"] as? [String: Any]
        XCTAssertEqual(output?["effort"] as? String, "medium")
        XCTAssertEqual((output?["format"] as? [String: Any])?["type"] as? String, "json_schema")
    }

    func testCompleteOpenAIUsesJSONModeAndSystemMessage() async throws {
        let stub = StubTransport(json: ["choices": [["message": ["content": "{\"files\":[]}"]]]])
        let text = try await LLMClient(transport: stub).complete(
            endpoint: openrouter, system: "sys", user: "hi", maxTokens: 100, jsonSchema: ["type": "object"], timeout: 10
        )
        XCTAssertEqual(text, "{\"files\":[]}")
        let body = bodyJSON(stub.requests[0])
        XCTAssertEqual((body["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        let messages = body["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.first?["role"] as? String, "system")
        XCTAssertTrue((messages?.first?["content"] as? String)?.contains("JSON Schema") == true)
        XCTAssertNil(body["output_config"])
    }

    func testCompleteSurfacesHTTPErrors() async {
        let stub = StubTransport(status: 401, json: ["error": ["message": "invalid x-api-key"]])
        do {
            _ = try await LLMClient(transport: stub).complete(endpoint: anthropic, system: "", user: "", maxTokens: 1, timeout: 1)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? LLMError, .http(status: 401, message: "invalid x-api-key"))
        }
    }

    func testJevClientUsesTransportAndDecides() async throws {
        let stub = StubTransport(json: ["answers": [:]])
        let endpoint = JevEndpoint(url: URL(string: "https://api.typesafe.ai/v1/systemone")!, apiKey: "ts", model: "jev", providerName: "typesafe")
        _ = try await JevClient(transport: stub).evaluate(input: JevInput(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap"), endpoint: endpoint, maxSuggestions: 3)
        XCTAssertEqual(stub.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer ts")

        let localEndpoint = JevEndpoint(url: URL(string: "http://localhost:8081/v1/systemone")!, apiKey: nil, model: "laya", providerName: "local")
        _ = try await JevClient(transport: stub).evaluate(input: JevInput(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap"), endpoint: localEndpoint, maxSuggestions: 3)
        XCTAssertNil(stub.requests.last?.value(forHTTPHeaderField: "Authorization"))
    }

    func testJevClientHTTPError() async {
        let stub = StubTransport(status: 500, json: ["error": "boom"])
        let endpoint = JevEndpoint(url: URL(string: "https://api.typesafe.ai/v1/systemone")!, apiKey: "ts", model: "jev", providerName: "typesafe")
        do {
            _ = try await JevClient(transport: stub).evaluate(input: JevInput(appName: "A", bundleID: "a"), endpoint: endpoint, maxSuggestions: 3)
            XCTFail("expected error")
        } catch let JevClientError.httpError(code, _) {
            XCTAssertEqual(code, 500)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}

final class SuggestionRoutingTests: XCTestCase {
    func testStartInteractive() {
        XCTAssertEqual(SuggestionRouting.start(mode: .interactive, hasImage: true, hasJev: true, screenChars: 0, hasRecentStream: false), .writer(route: "vision_paste"))
        XCTAssertEqual(SuggestionRouting.start(mode: .interactive, hasImage: false, hasJev: true, screenChars: 0, hasRecentStream: false), .jev)
        XCTAssertEqual(SuggestionRouting.start(mode: .interactive, hasImage: false, hasJev: true, isLocalJev: true, isReplyComposeField: true, screenChars: 0, hasRecentStream: false), .writer(route: "chat_reply"))
        XCTAssertEqual(SuggestionRouting.start(mode: .interactive, hasImage: false, hasJev: true, isLocalJev: true, isReplyComposeField: false, screenChars: 0, hasRecentStream: false), .jev)
        XCTAssertEqual(SuggestionRouting.start(mode: .interactive, hasImage: false, hasJev: false, screenChars: 0, hasRecentStream: false), .writer(route: nil))
    }

    func testStartPrewarmNeedsContextWithoutJev() {
        XCTAssertEqual(SuggestionRouting.start(mode: .prewarm, hasImage: false, hasJev: true, screenChars: 0, hasRecentStream: false), .jev)
        XCTAssertEqual(SuggestionRouting.start(mode: .prewarm, hasImage: false, hasJev: false, screenChars: 24, hasRecentStream: false), .skip)
        XCTAssertEqual(SuggestionRouting.start(mode: .prewarm, hasImage: false, hasJev: false, screenChars: 25, hasRecentStream: false), .writer(route: "prewarm"))
        XCTAssertEqual(SuggestionRouting.start(mode: .prewarm, hasImage: false, hasJev: false, screenChars: 0, hasRecentStream: true), .writer(route: "prewarm"))
    }

    func testAfterJev() {
        let instant = JevRouteOutcome.instant(suggestions: ["Grace"], route: "personal_fact", topConfidence: 0.9)
        for mode in [SuggestMode.interactive, .prewarm] {
            XCTAssertEqual(SuggestionRouting.afterJev(instant, needsReply: nil, mode: mode), .instant(suggestions: ["Grace"], route: "personal_fact"))
            XCTAssertEqual(SuggestionRouting.afterJev(.suppress(reason: "secret"), needsReply: nil, mode: mode), .suppress(reason: "secret"))
            XCTAssertEqual(SuggestionRouting.afterJev(.delegateToWriter(route: "prose"), needsReply: 0.1, mode: mode), .writer(route: "prose"))
            XCTAssertEqual(SuggestionRouting.afterJevFailure(mode: mode), .writer(route: nil))
        }
    }

    func testPrewarmSkipsChatRepliesThatDoNotNeedOne() {
        let reply = JevRouteOutcome.delegateToWriter(route: "chat_reply")
        XCTAssertEqual(SuggestionRouting.afterJev(reply, needsReply: 0.44, mode: .prewarm), .skip)
        XCTAssertEqual(SuggestionRouting.afterJev(reply, needsReply: 0.45, mode: .prewarm), .writer(route: "chat_reply"))
        XCTAssertEqual(SuggestionRouting.afterJev(reply, needsReply: 0.54, mode: .prewarm, localJev: true), .skip)
        XCTAssertEqual(SuggestionRouting.afterJev(reply, needsReply: 0.56, mode: .prewarm, localJev: true), .writer(route: "chat_reply"))
        XCTAssertEqual(SuggestionRouting.afterJev(reply, needsReply: nil, mode: .prewarm), .writer(route: "chat_reply"))
        XCTAssertEqual(SuggestionRouting.afterJev(reply, needsReply: 0.1, mode: .interactive), .writer(route: "chat_reply"))
    }

    func testLatencyLabel() {
        XCTAssertEqual(LatencyLabel.text(source: "prewarm", latencyMs: 1), "")
        XCTAssertEqual(LatencyLabel.text(source: "prewarm", latencyMs: 320), "320ms")
        XCTAssertEqual(LatencyLabel.text(source: "vision", latencyMs: 1500), "1.5s")
        XCTAssertEqual(LatencyLabel.text(source: "jev", latencyMs: 140), "140ms")
        XCTAssertEqual(LatencyLabel.text(source: "anthropic", latencyMs: 2100), "2.1s")
    }

    func testConfigToleratesUnknownAndMissingKeys() throws {
        let json = #"{"apiKey":"k","recordCamera":true,"cameraBackdrop":true,"model":"claude-haiku-5-5"}"#
        let c = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        XCTAssertEqual(c.apiKey, "k")
        XCTAssertEqual(c.model, "claude-haiku-5-5")
        XCTAssertEqual(c.count, Config().count)
        XCTAssertEqual(c.writerProvider, "anthropic")
    }
}
