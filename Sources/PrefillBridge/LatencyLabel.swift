import Foundation

/// The latency shown next to suggestions. Instant cache hits show nothing.
public enum LatencyLabel {
    public static func text(source: String, latencyMs: Int) -> String {
        switch source {
        case "prewarm":
            return latencyMs <= 5 ? "" : "\(latencyMs)ms"
        case "vision":
            if latencyMs <= 5 { return "" }
            return latencyMs < 1000 ? "\(latencyMs)ms" : seconds(latencyMs)
        case "jev":
            return "\(latencyMs)ms"
        default:
            return seconds(latencyMs)
        }
    }

    private static func seconds(_ ms: Int) -> String {
        String(format: "%.1fs", Double(ms) / 1000.0)
    }
}
