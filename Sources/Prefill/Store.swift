import AppKit
import Contacts
import PrefillBridge
import SQLite3

enum Paths {
    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".prefill")
    static let config = dir.appendingPathComponent("config.json")
    static let accepted = dir.appendingPathComponent("accepted.jsonl")
    static let log = dir.appendingPathComponent("prefill.log")
    static let lastPrompt = dir.appendingPathComponent("last-prompt.txt")
    static let lastJev = dir.appendingPathComponent("last-jev.json")
    static let streamBuffer = dir.appendingPathComponent("stream-buffer.txt")
    static let telemetry = dir.appendingPathComponent("telemetry.jsonl")

    static func ensure() {
        try? FileManager.default.createDirectory(at: Brain.dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: config.path) {
            let c = Config()
            if let data = try? JSONEncoder.pretty.encode(c) { try? data.write(to: config) }
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }
}

enum Log {
    static func write(_ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: Paths.log) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: Paths.log)
        }
    }
}

// MARK: - Profile

enum Profile {
    static let blank = ["First name:", "Last name:", "Email:", "Phone:", "Address:", "Company:", "Job title:"]
        .joined(separator: "\n") + "\n"

    /// Creates brain/me.md from the macOS "Me" contact card, or fills it in later if it is still the blank form.
    static func ensure() {
        guard isUnfilled(Brain.me) else { return }
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { granted, _ in
            var lines: [String] = []
            if granted, let me = try? store.unifiedMeContactWithKeys(toFetch: [
                CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactEmailAddressesKey,
                CNContactPhoneNumbersKey, CNContactPostalAddressesKey, CNContactOrganizationNameKey,
                CNContactJobTitleKey, CNContactBirthdayKey, CNContactUrlAddressesKey,
            ] as [CNKeyDescriptor]) {
                lines.append("First name: \(me.givenName)")
                lines.append("Last name: \(me.familyName)")
                if !me.nickname.isEmpty { lines.append("Nickname: \(me.nickname)") }
                for e in me.emailAddresses { lines.append("Email (\(label(e.label))): \(e.value)") }
                for p in me.phoneNumbers { lines.append("Phone (\(label(p.label))): \(p.value.stringValue)") }
                for a in me.postalAddresses {
                    let v = a.value
                    lines.append("Address (\(label(a.label))): \(v.street), \(v.city), \(v.state) \(v.postalCode), \(v.country)")
                }
                if !me.organizationName.isEmpty { lines.append("Company: \(me.organizationName)") }
                if !me.jobTitle.isEmpty { lines.append("Job title: \(me.jobTitle)") }
                if let b = me.birthday, let y = b.year, let m = b.month, let d = b.day { lines.append("Birthday: \(y)-\(m)-\(d)") }
                for u in me.urlAddresses { lines.append("Website: \(u.value)") }
            }
            fill(Brain.me, with: lines.isEmpty ? blank : lines.joined(separator: "\n") + "\n")
        }
    }

    /// Checks again before writing, because the person may have typed while macOS was asking for access.
    static func fill(_ file: URL, with text: String) {
        guard isUnfilled(file), text != (try? String(contentsOf: file, encoding: .utf8)) else { return }
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }

    private static func isUnfilled(_ file: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return true }
        return (try? String(contentsOf: file, encoding: .utf8)) == blank
    }

    private static func label(_ l: String?) -> String {
        guard let l else { return "other" }
        return CNLabeledValue<NSString>.localizedString(forLabel: l)
    }
}

// MARK: - Accepted suggestions

struct Accepted: Codable {
    var ts: Date
    var app: String
    var field: String
    var text: String
}

enum Memory {
    static func record(_ a: Accepted) {
        guard var data = try? JSONEncoder().encode(a) else { return }
        data.append(0x0A)
        if let h = try? FileHandle(forWritingTo: Paths.accepted) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: Paths.accepted)
        }
    }

    static func recent(app: String, limit: Int = 15) -> [Accepted] {
        guard let s = try? String(contentsOf: Paths.accepted, encoding: .utf8) else { return [] }
        let all = s.split(separator: "\n").suffix(500).compactMap { try? JSONDecoder().decode(Accepted.self, from: Data($0.utf8)) }
        return Array(all.filter { $0.app == app }.suffix(limit))
    }
}

// MARK: - Telemetry (Hillclimb metrics)

enum TelemetryStore {
    private static let queue = DispatchQueue(label: "prefill.telemetry", qos: .utility)

    static func record(_ event: TelemetryEvent) {
        queue.async {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            guard var data = try? enc.encode(event) else { return }
            data.append(0x0A)
            if let h = try? FileHandle(forWritingTo: Paths.telemetry) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: Paths.telemetry)
            }
        }
    }

    static func recent(limit: Int = 500) -> [TelemetryEvent] {
        guard let raw = try? String(contentsOf: Paths.telemetry, encoding: .utf8) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return raw.split(separator: "\n").suffix(limit).compactMap {
            try? dec.decode(TelemetryEvent.self, from: Data($0.utf8))
        }
    }
}

// MARK: - Browser history

/// Reads browser history files, so call it off the main thread (the suggestion pipeline does).
enum BrowserHistory {
    /// Guards `cache` and serialises rebuilds so concurrent callers never copy the history files twice.
    private static let lock = NSLock()
    private static var cache: (date: Date, top: String, typed: String, candidates: [URLCandidate])?

    /// Most-visited sites and recently typed URLs across installed browsers. Cached 15 minutes.
    static func summary() -> (top: String, typed: String) {
        let c = loadCache()
        return (c.top, c.typed)
    }

    /// Structured ranked site/URL candidates for the Jev value picker.
    static func candidates(limit: Int = 45) -> [URLCandidate] {
        Array(loadCache().candidates.prefix(limit))
    }

    private static func loadCache() -> (date: Date, top: String, typed: String, candidates: [URLCandidate]) {
        lock.lock()
        defer { lock.unlock() }
        if let c = cache, Date().timeIntervalSince(c.date) < 900 { return c }
        var hostScore: [String: Int] = [:]
        var typed: [(Double, String)] = []
        let fm = FileManager.default
        let support = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let bases = ["Google/Chrome", "Arc/User Data", "BraveSoftware/Brave-Browser", "Microsoft Edge", "Chromium", "Google/Chrome Beta"]
        for base in bases {
            let root = support.appendingPathComponent(base)
            guard let profiles = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for p in profiles where p == "Default" || p.hasPrefix("Profile ") {
                let file = root.appendingPathComponent(p).appendingPathComponent("History")
                query(file, "SELECT url, visit_count + typed_count * 5, typed_count, last_visit_time FROM urls ORDER BY visit_count + typed_count * 5 DESC LIMIT 1500") { url, score, typedCount, last in
                    if let h = host(url) { hostScore[h, default: 0] += score }
                    if typedCount > 0 { typed.append((last, url)) }
                }
            }
        }
        let safari = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Safari/History.db")
        query(safari, "SELECT url, visit_count, 0, 0 FROM history_items ORDER BY visit_count DESC LIMIT 1500") { url, score, _, _ in
            if let h = host(url) { hostScore[h, default: 0] += score }
        }
        let rankedHosts = hostScore.sorted { $0.value > $1.value }
        let top = rankedHosts.prefix(40).map { "\($0.key) (\($0.value))" }.joined(separator: ", ")
        var seenTyped = Set<String>()
        let recentTypedList = typed.sorted { $0.0 > $1.0 }.map(\.1).filter { seenTyped.insert($0).inserted }
        let recentTyped = recentTypedList.prefix(20).joined(separator: "\n")

        var seenCandidate = Set<String>()
        var urlCandidates: [URLCandidate] = []
        for (domain, score) in rankedHosts.prefix(35) {
            if seenCandidate.insert(domain.lowercased()).inserted {
                urlCandidates.append(URLCandidate(value: domain, display: "\(domain) (score \(score))", score: score))
            }
        }
        for url in recentTypedList.prefix(15) {
            let clean = compactURL(url)
            if !clean.isEmpty, seenCandidate.insert(clean.lowercased()).inserted {
                urlCandidates.append(URLCandidate(value: clean, display: "\(clean) (recently typed)", score: 1))
            }
        }

        let built = (Date(), top, recentTyped, urlCandidates)
        cache = built
        return built
    }

    private static func compactURL(_ raw: String) -> String {
        guard let u = URL(string: raw), let h = u.host, raw.hasPrefix("http") else { return "" }
        let cleanHost = h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
        let path = u.path == "/" ? "" : u.path
        let combined = cleanHost + path
        return combined.count <= 80 ? combined : cleanHost
    }

    private static func host(_ url: String) -> String? {
        guard let h = URL(string: url)?.host, url.hasPrefix("http") else { return nil }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    private static func query(_ file: URL, _ sql: String, row: (String, Int, Int, Double) -> Void) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return }
        // Browsers lock their history DB; read a copy.
        let tmp = fm.temporaryDirectory.appendingPathComponent("prefill-\(UUID().uuidString).db")
        defer { try? fm.removeItem(at: tmp); try? fm.removeItem(atPath: tmp.path + "-wal") }
        guard (try? fm.copyItem(at: file, to: tmp)) != nil else { return }
        try? fm.copyItem(atPath: file.path + "-wal", toPath: tmp.path + "-wal")
        var db: OpaquePointer?
        guard sqlite3_open_v2(tmp.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let c = sqlite3_column_text(stmt, 0) else { continue }
            row(String(cString: c), Int(sqlite3_column_int64(stmt, 1)), Int(sqlite3_column_int64(stmt, 2)), sqlite3_column_double(stmt, 3))
        }
    }
}

/// Whole-app pause, persisted so it survives relaunch and login.
enum PauseState {
    private static let key = "prefill.pausedUntil"

    static var until: Date? {
        get { UserDefaults.standard.object(forKey: key) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static var isActive: Bool {
        guard let u = until else { return false }
        if u <= Date() { until = nil; return false }
        return true
    }
}
