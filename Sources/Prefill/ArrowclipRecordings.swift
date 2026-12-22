import AppKit
import Foundation

/// Recordings made by the companion app Arrowclip. Arrowclip writes each one to
/// `~/Library/Application Support/Arrowclip/Recordings/<yyyyMMdd-HHmmss>/` (`recording.mp4`, `transcript.txt`,
/// `contact-sheet.jpg`, `recording.json`) and copies the `recording.mp4` file URL to the clipboard.
/// Everything here is a no-op when Arrowclip is not installed.
enum ArrowclipRecordings {
    struct Metadata: Decodable {
        var createdAt: Date
        var durationSeconds: Double
        var sourceApp: String
        var sourceBundleID: String
        var sourceWindowTitle: String
        var transcript: String
    }

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Arrowclip/Recordings", isDirectory: true)
    }

    /// Recording folder names currently on disk.
    static func folderNames() -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return entries.filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Metadata for one recording folder, or nil until Arrowclip has finished writing `recording.json`.
    static func metadata(folder: String) -> Metadata? {
        let url = directory.appendingPathComponent(folder).appendingPathComponent("recording.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(Metadata.self, from: data)
    }

    /// Stream summary for a recording, matching what Prefill recorded for its own recordings before.
    static func summary(_ m: Metadata) -> String {
        let dur = String(format: "%.0fs", max(1, m.durationSeconds))
        let transcript = m.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = m.sourceWindowTitle.isEmpty ? m.sourceApp : "\(m.sourceApp) (\(m.sourceWindowTitle))"
        return transcript.isEmpty
            ? "Recorded \(dur) video of \(source)"
            : "Recorded \(dur) video of \(source): \"\(transcript)\""
    }

    /// True when the clipboard holds a file inside Arrowclip's Recordings folder.
    static func pasteboardHoldsRecording(_ pb: NSPasteboard = .general) -> Bool {
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        let root = directory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        return urls.contains { $0.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root) }
    }
}
