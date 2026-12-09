import AutocompleteCore
import Foundation
import PrefillBridge

struct SuggestError: Error, CustomStringConvertible {
    let description: String
}

struct SuggestOutcome: Sendable, Equatable {
    var suggestions: [String]
    var source: String      // "jev", "anthropic", "openrouter", "openai", "prewarm"
    var route: String?
    var latencyMs: Int
}

/// Thread-safe high-water mark so streaming emits only when a new completed suggestion arrives.
private final class EmittedTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var maxEmitted = 0

    func shouldEmit(count: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard count > maxEmitted else { return false }
        maxEmitted = count
        return true
    }
}

/// One pipeline for interactive and background (prewarm) suggestions: Jev routing, then the writer if needed.
/// Stateless; cancel a request by cancelling the Task that awaits it.
struct Suggester: Sendable {
    private let jev: JevClient
    private let llm: LLMClient

    init(transport: HTTPTransport = URLSessionTransport()) {
        jev = JevClient(transport: transport)
        llm = LLMClient(transport: transport)
    }

    /// Interactive requests return a result or an error to show. Prewarm requests return only usable drafts.
    /// Returns nil when cancelled or when there is nothing worth showing or caching.
    func suggest(
        _ ctx: FieldContext,
        mode: SuggestMode,
        config: Config,
        onPartial: (@Sendable (SuggestOutcome) async -> Void)? = nil
    ) async -> Result<SuggestOutcome, SuggestError>? {
        let jevEndpoint = config.resolvedJevEndpoint()
        let isReplyCompose = !ctx.isSingleLine || FieldClassifier.isReplyComposeField(
            role: ctx.role,
            subrole: ctx.subrole,
            labels: ctx.rawContext.labels + Array(ctx.descriptors.values),
            placeholder: ctx.rawContext.placeholder,
            inBrowserChrome: ctx.inBrowserChrome
        )
        let start = SuggestionRouting.start(
            mode: mode,
            hasImage: ctx.attachedImageJPEG != nil,
            hasJev: jevEndpoint != nil,
            isLocalJev: jevEndpoint?.providerName == "local",
            isReplyComposeField: isReplyCompose,
            screenChars: ctx.screenBefore.count,
            hasRecentStream: !ctx.recentStream.isEmpty
        )

        let step: SuggestionRouting.Step
        var jevMs = 0
        switch start {
        case .skip:
            return nil
        case .writer(let route):
            step = .writer(route: route)
        case .jev:
            guard let endpoint = jevEndpoint else { return nil }
            do {
                let call = try await jev.evaluate(input: buildJevInput(ctx), endpoint: endpoint, maxSuggestions: config.count)
                jevMs = call.elapsedMs
                step = SuggestionRouting.afterJev(
                    call.outcome,
                    needsReply: call.response.answers["needs_reply"]?.noul,
                    mode: mode,
                    localJev: endpoint.providerName == "local"
                )
                if mode == .interactive {
                    Self.writeLastJevDebug(call: call, ctx: ctx, endpoint: endpoint)
                    Log.write("jev \(call.elapsedMs)ms \(endpoint.providerName) \(ctx.bundleID) [\(ctx.label)] -> \(Self.describe(step))")
                }
            } catch is CancellationError {
                return nil
            } catch {
                if mode == .interactive {
                    Log.write("jev error \(endpoint.providerName) \(ctx.bundleID): \(error) (falling back to writer)")
                }
                step = SuggestionRouting.afterJevFailure(mode: mode)
            }
        }
        if Task.isCancelled { return nil }

        switch step {
        case .skip:
            return nil
        case .instant(let suggestions, let route):
            let filtered = PrefillCompatibility.filterSuggestions(suggestions, context: ctx.rawContext, isSingleLine: ctx.isSingleLine)
            switch mode {
            case .interactive:
                return .success(SuggestOutcome(suggestions: filtered, source: "jev", route: route, latencyMs: jevMs))
            case .prewarm:
                guard !filtered.isEmpty else { return nil }
                return .success(SuggestOutcome(suggestions: filtered, source: "prewarm", route: route, latencyMs: jevMs))
            }
        case .suppress(let reason):
            guard mode == .interactive else { return nil }
            TelemetryStore.record(TelemetryEvent(kind: .suppressed, source: "jev", route: reason, bundleID: ctx.bundleID, latencyMs: jevMs))
            return .success(SuggestOutcome(suggestions: [], source: "jev", route: reason, latencyMs: jevMs))
        case .writer(let route):
            return await write(ctx, mode: mode, config: config, route: route, onPartial: onPartial)
        }
    }

    private static func describe(_ step: SuggestionRouting.Step) -> String {
        switch step {
        case .instant(let items, let route): return "instant \(route) \(items.count) suggestions"
        case .suppress(let reason): return "suppress \(reason)"
        case .writer(let route): return "writer(\(route ?? "default"))"
        case .skip: return "skip"
        }
    }

    // MARK: - Writer (Anthropic, OpenRouter, OpenAI / Ollama compatible)

    private func write(
        _ ctx: FieldContext,
        mode: SuggestMode,
        config: Config,
        route: String?,
        onPartial: (@Sendable (SuggestOutcome) async -> Void)? = nil
    ) async -> Result<SuggestOutcome, SuggestError>? {
        let (stableNotes, dynamicNotes) = Brain.promptNotes(for: ctx)
        let userText = Self.prompt(ctx, count: config.count)
        if mode == .interactive {
            let debugNotes = dynamicNotes.isEmpty ? stableNotes : "\(stableNotes)\n\(dynamicNotes)"
            try? "\(debugNotes)\n\n\(userText)".write(to: Paths.lastPrompt, atomically: true, encoding: .utf8)
        }
        let endpoint: ProviderEndpoint
        switch ProviderResolver.resolve(config) {
        case .success(let e): endpoint = e
        case .failure(let e): return mode == .interactive ? .failure(SuggestError(description: e.description)) : nil
        }

        let body = endpoint.isAnthropic
            ? WriterCodec.buildAnthropicBody(model: endpoint.model, effort: config.effort, notes: stableNotes, dynamicNotes: dynamicNotes, userText: userText, imageJPEG: ctx.attachedImageJPEG)
            : WriterCodec.buildOpenAIBody(model: endpoint.model, notes: stableNotes, dynamicNotes: dynamicNotes, userText: userText, imageJPEG: ctx.attachedImageJPEG, jsonMode: config.openaiJSONMode)
        let source = mode == .prewarm ? "prewarm" : (ctx.attachedImageJPEG != nil ? "vision" : endpoint.sourceName)
        let started = Date()

        let parsed: Result<[String], SuggestError>
        do {
            if mode == .interactive, let onPartial {
                let rawCtx = ctx.rawContext
                let isSingleLine = ctx.isSingleLine
                let emitted = EmittedTracker()
                let (text, status, errData) = try await llm.sendStreaming(endpoint: endpoint, body: body, timeout: 30) { accumulated in
                    let completed = WriterCodec.extractCompletedSuggestions(fromPartialJSON: accumulated)
                    let filtered = PrefillCompatibility.filterSuggestions(completed, context: rawCtx, isSingleLine: isSingleLine)
                    if emitted.shouldEmit(count: filtered.count) {
                        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
                        await onPartial(SuggestOutcome(suggestions: filtered, source: source, route: route, latencyMs: elapsed))
                    }
                }
                if status >= 400 {
                    let raw = endpoint.isAnthropic
                        ? WriterCodec.parseAnthropicResponse(data: errData, statusCode: status)
                        : WriterCodec.parseOpenAIResponse(data: errData, statusCode: status)
                    parsed = raw.mapError { SuggestError(description: $0.description) }
                } else if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parsed = .success([])
                } else {
                    let full = WriterCodec.extractSuggestionList(fromJSONText: text)
                    switch full {
                    case .success(let items):
                        parsed = .success(items)
                    case .failure(let err):
                        let partial = WriterCodec.extractCompletedSuggestions(fromPartialJSON: text)
                        parsed = partial.isEmpty ? .failure(SuggestError(description: err.description)) : .success(partial)
                    }
                }
            } else {
                let (data, status) = try await llm.send(endpoint: endpoint, body: body, timeout: mode == .prewarm ? 22 : 30)
                let raw = endpoint.isAnthropic
                    ? WriterCodec.parseAnthropicResponse(data: data, statusCode: status)
                    : WriterCodec.parseOpenAIResponse(data: data, statusCode: status)
                parsed = raw.mapError { SuggestError(description: $0.description) }
            }
        } catch let err as URLError where err.code == .cancelled {
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            parsed = .failure(SuggestError(description: error.localizedDescription))
        }
        if Task.isCancelled { return nil }
        let ms = Int(Date().timeIntervalSince(started) * 1000)

        switch (parsed, mode) {
        case (.success(let items), .interactive):
            let filtered = PrefillCompatibility.filterSuggestions(items, context: ctx.rawContext, isSingleLine: ctx.isSingleLine)
            Log.write("ok \(ms)ms \(source) \(ctx.bundleID) [\(ctx.label)] -> \(filtered.count) suggestions")
            return .success(SuggestOutcome(suggestions: filtered, source: source, route: route, latencyMs: ms))
        case (.success(let items), .prewarm):
            let filtered = PrefillCompatibility.filterSuggestions(items, context: ctx.rawContext, isSingleLine: ctx.isSingleLine)
            guard !filtered.isEmpty else { return nil }
            Log.write("prewarm(prewarm) \(ms)ms \(endpoint.sourceName) \(ctx.bundleID) [\(ctx.windowTitle)] -> \(filtered.count) drafts")
            return .success(SuggestOutcome(suggestions: filtered, source: source, route: route, latencyMs: ms))
        case (.failure(let e), .interactive):
            Log.write("error \(ms)ms \(source) \(e)")
            TelemetryStore.record(TelemetryEvent(kind: .error, source: source, route: route, bundleID: ctx.bundleID, latencyMs: ms))
            return .failure(e)
        case (.failure(let e), .prewarm):
            Log.write("prewarm error \(ms)ms \(endpoint.sourceName): \(e)")
            return nil
        }
    }

    // MARK: - Jev input

    private func buildJevInput(_ ctx: FieldContext) -> JevInput {
        let profileMarkdown = (try? String(contentsOf: Brain.me, encoding: .utf8)) ?? ""
        let profileCandidates = ctx.inBrowserChrome ? [] : ProfileParser.parse(profileMarkdown)

        let wantsURLs = ctx.inBrowserChrome
            || (PrefillCompatibility.isBrowser(ctx.bundleID) && ctx.role == "AXTextField" && ctx.pageURL == nil)
            || ctx.descriptors.values.contains(where: { v in
                let l = v.lowercased()
                return l.contains("url") || l.contains("website") || l.contains("homepage")
            })
        let urlCandidates = wantsURLs ? BrowserHistory.candidates(limit: JevRouter.maxURLOptions) : []

        let recentCandidates = ctx.inBrowserChrome
            ? []
            : Memory.recent(app: ctx.bundleID, limit: JevRouter.maxRecentOptions).map {
                RecentCandidate(field: $0.field, value: $0.text)
            }

        return JevInput(
            appName: ctx.appName,
            bundleID: ctx.bundleID,
            windowTitle: ctx.windowTitle,
            pageURL: ctx.pageURL,
            role: ctx.role,
            descriptors: ctx.descriptors,
            inBrowserChrome: ctx.inBrowserChrome,
            textBefore: ctx.textBefore,
            textAfter: ctx.textAfter,
            screenBefore: ctx.screenBefore,
            screenAfter: ctx.screenAfter,
            recentStream: ctx.recentStream,
            profileCandidates: profileCandidates,
            urlCandidates: urlCandidates,
            recentCandidates: recentCandidates
        )
    }

    private static func writeLastJevDebug(call: JevCallResult, ctx: FieldContext, endpoint: JevEndpoint) {
        let outcomeText: String
        switch call.outcome {
        case .instant(let items, let route, let conf):
            outcomeText = "instant(\(route), conf=\(String(format: "%.2f", conf)), items=\(items))"
        case .suppress(let reason):
            outcomeText = "suppress(\(reason))"
        case .delegateToWriter(let route):
            outcomeText = "delegateToWriter(\(route))"
        }
        let rawObj = (try? JSONSerialization.jsonObject(with: call.rawResponseData)) ?? [:]
        let summary: [String: Any] = [
            "provider": endpoint.providerName,
            "model": call.response.model ?? endpoint.model,
            "elapsedMs": call.elapsedMs,
            "app": ctx.bundleID,
            "field": ctx.label,
            "inBrowserChrome": ctx.inBrowserChrome,
            "outcome": outcomeText,
            "response": rawObj,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Paths.lastJev, options: .atomic)
        }
    }

    static func prompt(_ c: FieldContext, count: Int) -> String {
        let wantsHistory = c.inBrowserChrome || (PrefillCompatibility.isBrowser(c.bundleID) && c.role == "AXTextField" && c.pageURL == nil)
        let history = wantsHistory ? BrowserHistory.summary() : (top: "", typed: "")
        let mem = Memory.recent(app: c.bundleID).map { (field: $0.field, text: $0.text) }
        let input = WriterInput(
            appName: c.appName,
            bundleID: c.bundleID,
            windowTitle: c.windowTitle,
            pageURL: c.pageURL,
            role: c.role,
            descriptors: c.descriptors,
            inBrowserChrome: c.inBrowserChrome,
            textBefore: c.textBefore,
            textAfter: c.textAfter,
            screenBefore: c.screenBefore,
            screenAfter: c.screenAfter,
            recentStream: c.recentStream,
            browserHistoryTop: history.top,
            browserHistoryTyped: history.typed,
            recentAccepted: mem,
            attachedImageJPEG: c.attachedImageJPEG,
            attachedImageNote: c.attachedImageNote
        )
        return WriterCodec.buildUserPrompt(input, count: count)
    }
}
