import Foundation

public struct AppSuggestionPauses: Codable, Equatable {
    public private(set) var until: [String: Date] = [:]
    public init() {}
    public func isPaused(_ bundleID: String, now: Date = Date()) -> Bool {
        guard let expiry = until[bundleID] else { return false }
        return expiry > now
    }
    public mutating func pause(_ bundleID: String, until date: Date) { until[bundleID] = date }
    public mutating func resume(_ bundleID: String) { until.removeValue(forKey: bundleID) }
}
