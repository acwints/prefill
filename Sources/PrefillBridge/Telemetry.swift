import Foundation

public enum TelemetryKind: String, Codable, Sendable {
    case shown
    case accepted
    case dismissed
    case typedOver
    case suppressed
    case error
}

public struct TelemetryEvent: Codable, Equatable, Sendable {
    public var ts: Date
    public var kind: TelemetryKind
    public var source: String   // "jev", "prewarm", "anthropic", "openai", "openrouter"
    public var route: String?
    public var bundleID: String
    public var latencyMs: Int
    public var suggestionCount: Int
    public var acceptedIndex: Int?

    public init(
        ts: Date = Date(),
        kind: TelemetryKind,
        source: String,
        route: String? = nil,
        bundleID: String,
        latencyMs: Int,
        suggestionCount: Int = 0,
        acceptedIndex: Int? = nil
    ) {
        self.ts = ts
        self.kind = kind
        self.source = source
        self.route = route
        self.bundleID = bundleID
        self.latencyMs = latencyMs
        self.suggestionCount = suggestionCount
        self.acceptedIndex = acceptedIndex
    }
}

public struct TelemetrySummary: Equatable, Sendable {
    public var shown: Int
    public var accepted: Int
    public var dismissed: Int
    public var typedOver: Int
    public var suppressed: Int
    public var acceptRate: Double
    public var p50LatencyMs: Int
    public var p95LatencyMs: Int
    public var p50BySource: [String: Int]

    public static func compute(from events: [TelemetryEvent]) -> TelemetrySummary {
        var shown = 0
        var accepted = 0
        var dismissed = 0
        var typedOver = 0
        var suppressed = 0
        var allLatencies: [Int] = []
        var bySource: [String: [Int]] = [:]

        for e in events {
            switch e.kind {
            case .shown:
                shown += 1
                allLatencies.append(e.latencyMs)
                bySource[e.source, default: []].append(e.latencyMs)
            case .accepted:
                accepted += 1
            case .dismissed:
                dismissed += 1
            case .typedOver:
                typedOver += 1
            case .suppressed:
                suppressed += 1
            case .error:
                break
            }
        }

        let rate = shown > 0 ? Double(accepted) / Double(shown) : 0
        var sourceP50: [String: Int] = [:]
        for (src, vals) in bySource {
            sourceP50[src] = percentile(vals, p: 0.5)
        }

        return TelemetrySummary(
            shown: shown,
            accepted: accepted,
            dismissed: dismissed,
            typedOver: typedOver,
            suppressed: suppressed,
            acceptRate: rate,
            p50LatencyMs: percentile(allLatencies, p: 0.5),
            p95LatencyMs: percentile(allLatencies, p: 0.95),
            p50BySource: sourceP50
        )
    }

    private static func percentile(_ values: [Int], p: Double) -> Int {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }
}
