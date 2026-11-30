import Foundation

public struct ProfileCandidate: Equatable, Sendable {
    public var label: String
    public var value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public struct URLCandidate: Equatable, Sendable {
    public var value: String
    public var display: String
    public var score: Int

    public init(value: String, display: String? = nil, score: Int = 0) {
        self.value = value
        self.display = display ?? value
        self.score = score
    }
}

public struct RecentCandidate: Equatable, Sendable {
    public var field: String
    public var value: String

    public init(field: String, value: String) {
        self.field = field
        self.value = value
    }
}

/// Parses `Key: Value` lines from `~/.prefill/brain/me.md` into structured profile facts
/// (including derived full name and parsed address components).
public enum ProfileParser {
    public static func parse(_ markdown: String) -> [ProfileCandidate] {
        var raw: [ProfileCandidate] = []
        var firstName: String?
        var lastName: String?

        for rawLine in markdown.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "**", with: "")
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty, value.count <= 200 else { continue }

            raw.append(ProfileCandidate(label: key, value: value))

            let lowerKey = key.lowercased()
            if lowerKey == "first name" || lowerKey == "given name" {
                firstName = firstName ?? value
            } else if lowerKey == "last name" || lowerKey == "family name" {
                lastName = lastName ?? value
            } else if lowerKey.hasPrefix("address") {
                raw.append(contentsOf: parseAddressParts(value, prefix: key))
            }
        }

        if let firstName, let lastName {
            raw.insert(ProfileCandidate(label: "Full name", value: "\(firstName) \(lastName)"), at: 0)
        }

        var seenValues = Set<String>()
        return raw.filter { seenValues.insert($0.value.lowercased()).inserted }
    }

    /// Best-effort split for `street, city, ST 12345, Country` (the format seeded by `Profile.ensure()`).
    private static func parseAddressParts(_ address: String, prefix: String) -> [ProfileCandidate] {
        let parts = address
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count >= 3 else { return [] }

        var out: [ProfileCandidate] = []
        out.append(ProfileCandidate(label: "\(prefix) street", value: parts[0]))
        out.append(ProfileCandidate(label: "\(prefix) city", value: parts[1]))

        let stateZipTokens = parts[2].split(whereSeparator: \.isWhitespace).map(String.init)
        if stateZipTokens.count >= 2, let zip = stateZipTokens.last, zip.contains(where: \.isNumber) {
            let state = stateZipTokens.dropLast().joined(separator: " ")
            if !state.isEmpty { out.append(ProfileCandidate(label: "\(prefix) state", value: state)) }
            out.append(ProfileCandidate(label: "\(prefix) postal code", value: zip))
        } else if !parts[2].isEmpty {
            out.append(ProfileCandidate(label: "\(prefix) state/zip", value: parts[2]))
        }

        if parts.count >= 4 {
            out.append(ProfileCandidate(label: "\(prefix) country", value: parts[3]))
        }
        return out
    }
}

public enum CandidateMatcher {
    /// Computes the verbatim suffix to insert at the cursor for `candidate` given `textBefore`.
    /// Returns `nil` if `textBefore` doesn't match the prefix of `candidate` or already completes it.
    public static func insertableSuffix(
        candidate: String,
        textBefore: String,
        isURL: Bool = false
    ) -> String? {
        let trimmedCandidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCandidate.isEmpty else { return nil }

        if textBefore.isEmpty {
            return trimmedCandidate
        }

        let effectivePrefix: String
        if isURL {
            effectivePrefix = stripURLScheme(textBefore)
        } else {
            effectivePrefix = textBefore
        }

        let comparableCandidate = isURL ? stripURLScheme(trimmedCandidate) : trimmedCandidate
        let lowerCandidate = comparableCandidate.lowercased()
        let lowerPrefix = effectivePrefix.lowercased()

        if lowerPrefix.isEmpty {
            return comparableCandidate
        }
        guard lowerCandidate.hasPrefix(lowerPrefix) else {
            return nil
        }
        guard comparableCandidate.count > effectivePrefix.count else {
            return nil // Already complete.
        }
        return String(comparableCandidate.dropFirst(effectivePrefix.count))
    }

    private static func stripURLScheme(_ s: String) -> String {
        let lower = s.lowercased()
        for prefix in ["https://www.", "http://www.", "https://", "http://", "www."] {
            if lower.hasPrefix(prefix) {
                return String(s.dropFirst(prefix.count))
            }
        }
        return s
    }
}
