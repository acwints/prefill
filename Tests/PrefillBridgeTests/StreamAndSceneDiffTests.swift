import Foundation
import PrefillBridge
import XCTest

final class StreamAndSceneDiffTests: XCTestCase {
    func testSceneDiffIgnoresSmallCursorSizedChangeAndDetectsLargeUITransition() {
        let base = LumaThumbnail(pixels: [Float](repeating: 0.2, count: LumaThumbnail.pixelCount))

        // Change only 1 block (cursor moving in one 8×6 cell): 4th-highest block stays 0.
        var cursorPixels = base.pixels
        for y in 0..<6 {
            for x in 0..<8 {
                cursorPixels[y * LumaThumbnail.width + x] = 0.9
            }
        }
        let cursorMoved = LumaThumbnail(pixels: cursorPixels)
        XCTAssertFalse(SceneDiff.isSignificantChange(from: base, to: cursorMoved))

        // Change 6 blocks (e.g. a new chat message or modal appearing).
        var messagePixels = base.pixels
        for y in 0..<12 {
            for x in 0..<24 {
                messagePixels[y * LumaThumbnail.width + x] = 0.85
            }
        }
        let messageArrived = LumaThumbnail(pixels: messagePixels)
        XCTAssertTrue(SceneDiff.isSignificantChange(from: base, to: messageArrived))
    }

    func testStreamBufferEnforcesPrivacyScenesForPasswordManagersAndIncognito() {
        let buffer = StreamBuffer()
        let now = Date()

        XCTAssertFalse(buffer.append(
            StreamEvent(ts: now, kind: .windowFocus, app: "1Password", bundleID: "com.1password.1password", windowTitle: "Vault", text: "secret"),
            now: now
        ))
        XCTAssertFalse(buffer.append(
            StreamEvent(ts: now, kind: .windowFocus, app: "Chrome", bundleID: "com.google.Chrome", windowTitle: "Bank — Incognito", text: "balance"),
            now: now
        ))
        XCTAssertFalse(buffer.append(
            StreamEvent(ts: now, kind: .windowFocus, app: "Custom", bundleID: "com.example.private", windowTitle: "Secret", text: "nope"),
            excludedApps: ["com.example.private"],
            now: now
        ))
        XCTAssertTrue(buffer.snapshot(now: now).isEmpty)
    }

    func testStreamBufferDeduplicatesPrunesAndRendersChronologically() {
        let buffer = StreamBuffer(retentionSeconds: 600, maxEvents: 10)
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        // Old event outside retention should be pruned.
        buffer.append(StreamEvent(ts: t0.addingTimeInterval(-900), kind: .windowFocus, app: "Old", bundleID: "com.old", windowTitle: "Old"), now: t0.addingTimeInterval(-900))
        // Mail context.
        XCTAssertTrue(buffer.append(
            StreamEvent(ts: t0.addingTimeInterval(-120), kind: .screenChange, app: "Mail", bundleID: "com.apple.mail", windowTitle: "Flight", text: "Lands at 4:15pm"),
            now: t0.addingTimeInterval(-120)
        ))
        // Exact duplicate suppressed.
        XCTAssertFalse(buffer.append(
            StreamEvent(ts: t0.addingTimeInterval(-115), kind: .screenChange, app: "Mail", bundleID: "com.apple.mail", windowTitle: "Flight", text: "Lands at 4:15pm"),
            now: t0.addingTimeInterval(-115)
        ))
        // Spoken mic transcript.
        XCTAssertTrue(buffer.append(
            StreamEvent(ts: t0.addingTimeInterval(-30), kind: .speech, app: "Studio", bundleID: "prefill.mic", text: "Let me text Sarah 4:15"),
            now: t0.addingTimeInterval(-30)
        ))

        let rendered = buffer.renderForPrompt(maxChars: 2000, now: t0)
        XCTAssertFalse(rendered.contains("Old"))
        XCTAssertTrue(rendered.contains("[2m ago] Mail — Flight: Lands at 4:15pm"))
        XCTAssertTrue(rendered.contains("[30s ago] [mic] \"Let me text Sarah 4:15\""))
        // Chronological order: Mail before mic.
        let mailIdx = rendered.range(of: "Mail")!.lowerBound
        let micIdx = rendered.range(of: "[mic]")!.lowerBound
        XCTAssertLessThan(mailIdx, micIdx)
    }
}
