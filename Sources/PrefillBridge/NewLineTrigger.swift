import Foundation

public enum NewLineTrigger {
    public static func isEligible(before: String, after: String, isSingleLine: Bool) -> Bool {
        guard !isSingleLine, after.isEmpty,
              let newline = before.lastIndex(where: { $0.isNewline }) else { return false }
        return before[before.index(after: newline)...].allSatisfy { $0.isWhitespace }
    }
}
