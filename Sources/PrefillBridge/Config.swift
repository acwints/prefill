import Foundation

/// Settings persisted in `~/.prefill/config.json`. Pure value; loading and saving live in the app's `SettingsStore`.
public struct Config: Codable, Equatable, Sendable {
    public var apiKey: String? = nil
    public var model: String = "claude-opus-5-5"
    public var effort: String = "low"
    public var count: Int = 3
    public var excludedApps: [String] = ["com.1password.1password", "com.agilebits.onepassword7", "com.apple.keychainaccess"]
    /// Learn from what is typed and keep the brain notes up to date.
    public var learn: Bool = true
    /// Extra folders of markdown notes to draw on, e.g. an Obsidian vault. Read-only.
    public var vaults: [String] = []
    /// TypeSafe Jev fast router & value picker (optional; falls back to Claude when unset).
    public var useJev: Bool = true
    public var typesafeApiKey: String? = nil
    public var openrouterApiKey: String? = nil
    public var jevModel: String? = nil
    public var jevBaseURL: String? = nil
    /// Rolling 30-minute cross-app stream working memory ("On Air").
    public var liveStream: Bool = true
    /// Opt-in on-device live microphone transcription (macOS 26+ SpeechAnalyzer).
    public var studioMic: Bool = false
    /// Speculatively pre-draft replies on visual changes in messaging apps for ~0ms popovers.
    public var prewarm: Bool = true
    /// Keyboard ergonomics for accepting/cycling suggestions.
    public var acceptMode: AcceptMode = .smart
    /// Display mode: inline ghost text inside the focused box (default) or floating card.
    public var presentationMode: PresentationMode = .ghost
    /// Writer backend: "anthropic" (default), "openrouter", or "openai" (OpenAI / Ollama / llama-server compatible).
    public var writerProvider: String = "anthropic"
    public var openaiBaseURL: String? = "http://localhost:11434/v1"
    public var openaiApiKey: String? = nil
    public var openaiModel: String? = "llama3.2"
    /// Optional separate model for Brain consolidation & Viewer Chat when using an OpenAI-compatible router (e.g. llama-server --models-dir).
    public var openaiBrainModel: String? = nil
    /// Whether to send `response_format: json_object` to OpenAI-compatible writers. Disable for thinking models (e.g. Inkling 2 Mini) whose reasoning is truncated by JSON mode.
    public var openaiJSONMode: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey)
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        effort = try c.decodeIfPresent(String.self, forKey: .effort) ?? d.effort
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? d.count
        excludedApps = try c.decodeIfPresent([String].self, forKey: .excludedApps) ?? d.excludedApps
        learn = try c.decodeIfPresent(Bool.self, forKey: .learn) ?? d.learn
        vaults = try c.decodeIfPresent([String].self, forKey: .vaults) ?? d.vaults
        useJev = try c.decodeIfPresent(Bool.self, forKey: .useJev) ?? d.useJev
        typesafeApiKey = try c.decodeIfPresent(String.self, forKey: .typesafeApiKey)
        openrouterApiKey = try c.decodeIfPresent(String.self, forKey: .openrouterApiKey)
        jevModel = try c.decodeIfPresent(String.self, forKey: .jevModel)
        jevBaseURL = try c.decodeIfPresent(String.self, forKey: .jevBaseURL)
        liveStream = try c.decodeIfPresent(Bool.self, forKey: .liveStream) ?? d.liveStream
        studioMic = try c.decodeIfPresent(Bool.self, forKey: .studioMic) ?? d.studioMic
        prewarm = try c.decodeIfPresent(Bool.self, forKey: .prewarm) ?? d.prewarm
        acceptMode = try c.decodeIfPresent(AcceptMode.self, forKey: .acceptMode) ?? d.acceptMode
        presentationMode = try c.decodeIfPresent(PresentationMode.self, forKey: .presentationMode) ?? d.presentationMode
        writerProvider = try c.decodeIfPresent(String.self, forKey: .writerProvider) ?? d.writerProvider
        openaiBaseURL = try c.decodeIfPresent(String.self, forKey: .openaiBaseURL) ?? d.openaiBaseURL
        openaiApiKey = try c.decodeIfPresent(String.self, forKey: .openaiApiKey)
        openaiModel = try c.decodeIfPresent(String.self, forKey: .openaiModel) ?? d.openaiModel
        openaiBrainModel = try c.decodeIfPresent(String.self, forKey: .openaiBrainModel)
        openaiJSONMode = try c.decodeIfPresent(Bool.self, forKey: .openaiJSONMode) ?? d.openaiJSONMode
    }

    public func resolvedJevEndpoint(environment: [String: String] = ProcessInfo.processInfo.environment) -> JevEndpoint? {
        guard useJev else { return nil }
        return JevEndpoint.resolve(
            typesafeApiKey: typesafeApiKey,
            openrouterApiKey: openrouterApiKey,
            modelOverride: jevModel,
            baseURLOverride: jevBaseURL,
            environment: environment
        )
    }
}

