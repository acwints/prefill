import Foundation

// MARK: - Provider resolution

public enum ProviderKind: String, Equatable, Sendable {
    case anthropic, openrouter, openai

    /// Anything other than "openai" or "openrouter" means Anthropic, matching the settings UI.
    public init(setting: String) {
        switch setting.lowercased() {
        case "openai": self = .openai
        case "openrouter": self = .openrouter
        default: self = .anthropic
        }
    }
}

/// Where a request goes, with which key and model.
public struct ProviderEndpoint: Equatable, Sendable {
    public var kind: ProviderKind
    public var url: URL
    public var apiKey: String?
    public var model: String

    public init(kind: ProviderKind, url: URL, apiKey: String?, model: String) {
        self.kind = kind
        self.url = url
        self.apiKey = apiKey
        self.model = model
    }

    public var isAnthropic: Bool { kind == .anthropic }
    public var sourceName: String { kind.rawValue }
}

public enum ProviderError: Error, Equatable, CustomStringConvertible {
    case missingKey(ProviderKind)
    case invalidBaseURL

    public var description: String {
        switch self {
        case .missingKey(.anthropic): return "Add an Anthropic API key in Settings → Providers & keys."
        case .missingKey(.openrouter): return "Add an OpenRouter API key in Settings → Providers & keys."
        case .missingKey(.openai): return "Add an API key in Settings → Providers & keys."
        case .invalidBaseURL: return "Check the provider Base URL in Settings."
        }
    }
}

/// Single source of truth for which writer endpoint, key and model a request uses.
/// Empty or whitespace-only settings count as unset, so environment variables still apply.
public enum ProviderResolver {
    public static let anthropicURL = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let openRouterBase = "https://openrouter.ai/api/v1"
    public static let defaultOpenAIBase = "http://localhost:11434/v1"
    public static let defaultOpenAIModel = "llama3.2"

    public static func resolve(
        _ config: Config,
        modelOverride: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Result<ProviderEndpoint, ProviderError> {
        let kind = ProviderKind(setting: config.writerProvider)
        switch kind {
        case .anthropic:
            guard let key = nonEmpty(config.apiKey) ?? nonEmpty(environment["ANTHROPIC_API_KEY"]) else {
                return .failure(.missingKey(.anthropic))
            }
            return .success(ProviderEndpoint(kind: .anthropic, url: anthropicURL, apiKey: key, model: nonEmpty(modelOverride) ?? config.model))

        case .openrouter:
            guard let key = nonEmpty(config.openrouterApiKey) ?? nonEmpty(environment["OPENROUTER_API_KEY"]) else {
                return .failure(.missingKey(.openrouter))
            }
            guard let url = completionsURL(base: openRouterBase) else { return .failure(.invalidBaseURL) }
            return .success(ProviderEndpoint(kind: .openrouter, url: url, apiKey: key, model: nonEmpty(modelOverride) ?? config.model))

        case .openai:
            guard let url = completionsURL(base: nonEmpty(config.openaiBaseURL) ?? defaultOpenAIBase) else {
                return .failure(.invalidBaseURL)
            }
            let key = nonEmpty(config.openaiApiKey) ?? nonEmpty(environment["OPENAI_API_KEY"])
            return .success(ProviderEndpoint(
                kind: .openai,
                url: url,
                apiKey: key,
                model: nonEmpty(modelOverride) ?? nonEmpty(config.openaiModel) ?? defaultOpenAIModel
            ))
        }
    }

    private static func completionsURL(base: String) -> URL? {
        let trimmed = base.trimmingCharacters(in: CharacterSet(charactersIn: "/").union(.whitespacesAndNewlines))
        guard let url = URL(string: "\(trimmed)/chat/completions"),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

// MARK: - Transport

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

// MARK: - Client

/// Sends request bodies to the resolved provider with the right URL, headers and auth.
/// Body formats stay with their codecs (`WriterCodec`, `ChatCodec`); `complete` covers plain text prompts.
public struct LLMClient: Sendable {
    public static let anthropicVersion = "2026-10-21"
    public static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Models that accept server-side refusal fallbacks.
    public static let fallbackModels: Set<String> = [
        "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5", "claude-fable-5-2", "claude-fable-5-1",
    ]

    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    public static func makeRequest(endpoint: ProviderEndpoint, body: [String: Any], timeout: TimeInterval) -> URLRequest {
        var body = body
        var req = URLRequest(url: endpoint.url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if endpoint.isAnthropic {
            if fallbackModels.contains(endpoint.model) {
                body["fallbacks"] = "default"
                req.setValue(fallbackBeta, forHTTPHeaderField: "anthropic-beta")
            }
            req.setValue(endpoint.apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
        } else if let key = endpoint.apiKey, !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    /// Sends a provider-specific body and returns the raw response.
    public func send(endpoint: ProviderEndpoint, body: [String: Any], timeout: TimeInterval) async throws -> (data: Data, status: Int) {
        let (data, response) = try await transport.send(Self.makeRequest(endpoint: endpoint, body: body, timeout: timeout))
        return (data, response.statusCode)
    }

    /// Streams SSE text deltas from Anthropic or OpenAI-compatible endpoints, invoking `onText` with the accumulated text
    /// on every text delta so callers can render Suggestion #1 as soon as it completes.
    public func sendStreaming(
        endpoint: ProviderEndpoint,
        body: [String: Any],
        timeout: TimeInterval,
        onText: @Sendable (String) async -> Void
    ) async throws -> (text: String, status: Int, errorBody: Data?) {
        var streamBody = body
        streamBody["stream"] = true
        let req = Self.makeRequest(endpoint: endpoint, body: streamBody, timeout: timeout)
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            var errData = Data()
            for try await b in bytes {
                errData.append(b)
                if errData.count >= 16_384 { break }
            }
            return ("", http.statusCode, errData)
        }
        var accumulated = ""
        for try await line in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            switch WriterCodec.parseSSELine(line, anthropic: endpoint.isAnthropic) {
            case .text(let chunk):
                accumulated += chunk
                await onText(accumulated)
            case .error(let msg):
                throw LLMError.http(status: http.statusCode, message: msg)
            case .done:
                return (accumulated, http.statusCode, nil)
            case .ignore:
                continue
            }
        }
        return (accumulated, http.statusCode, nil)
    }

    /// One system + user prompt, returning the reply text. With `jsonSchema`, Anthropic uses structured
    /// output and OpenAI-compatible providers use JSON mode with the schema described in the system prompt.
    public func complete(
        endpoint: ProviderEndpoint,
        system: String,
        user: String,
        maxTokens: Int,
        effort: String? = nil,
        jsonSchema: [String: Any]? = nil,
        timeout: TimeInterval
    ) async throws -> String {
        let body = Self.completionBody(endpoint: endpoint, system: system, user: user, maxTokens: maxTokens, effort: effort, jsonSchema: jsonSchema)
        let (data, status) = try await send(endpoint: endpoint, body: body, timeout: timeout)
        return try Self.replyText(data: data, status: status, anthropic: endpoint.isAnthropic)
    }

    public static func completionBody(
        endpoint: ProviderEndpoint,
        system: String,
        user: String,
        maxTokens: Int,
        effort: String?,
        jsonSchema: [String: Any]?
    ) -> [String: Any] {
        if endpoint.isAnthropic {
            var body: [String: Any] = [
                "model": endpoint.model,
                "max_tokens": maxTokens,
                "system": system,
                "messages": [["role": "user", "content": user]],
            ]
            var output: [String: Any] = [:]
            if let effort { output["effort"] = effort }
            if let jsonSchema { output["format"] = ["type": "json_schema", "schema": jsonSchema] }
            if !output.isEmpty { body["output_config"] = output }
            return body
        }
        var sys = system
        var body: [String: Any] = ["model": endpoint.model, "max_tokens": maxTokens]
        if let jsonSchema,
           let data = try? JSONSerialization.data(withJSONObject: jsonSchema, options: [.sortedKeys]),
           let schemaText = String(data: data, encoding: .utf8) {
            sys += "\n\nReturn only a JSON object matching this JSON Schema:\n\(schemaText)"
            body["response_format"] = ["type": "json_object"]
        }
        body["messages"] = [["role": "system", "content": sys], ["role": "user", "content": user]]
        return body
    }

    public static func replyText(data: Data, status: Int, anthropic: Bool) throws -> String {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let message = (json?["error"] as? [String: Any])?["message"] as? String
            throw LLMError.http(status: status, message: message ?? String(data: data.prefix(300), encoding: .utf8) ?? "")
        }
        let text: String?
        if anthropic {
            text = (json?["content"] as? [[String: Any]])?.first(where: { $0["type"] as? String == "text" })?["text"] as? String
        } else {
            text = ((json?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
        }
        guard let text else { throw LLMError.missingContent }
        return text
    }
}

public enum LLMError: Error, Equatable, CustomStringConvertible {
    case http(status: Int, message: String)
    case missingContent

    public var description: String {
        switch self {
        case .http(let status, let message): return "HTTP \(status): \(message)"
        case .missingContent: return "Response had no text"
        }
    }
}
