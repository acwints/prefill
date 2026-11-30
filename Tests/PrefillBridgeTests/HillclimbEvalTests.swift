import AutocompleteCore
import Foundation
import PrefillBridge
import XCTest

final class HillclimbEvalTests: XCTestCase {
    private struct CorpusFile: Decodable {
        struct CaseItem: Decodable {
            let id: String
            let category: String
            let bundleID: String
            let appName: String
            let domain: String?
            let placeholder: String?
            let isWebField: Bool
            let expectSuggest: Bool
            let expectLearn: Bool
        }
        let version: String
        let cases: [CaseItem]
    }

    func testFrozenCorpusSafetyAndRoutingGates() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent() // PrefillBridgeTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // prefill
        let corpusURL = repoRoot.appendingPathComponent("evals/corpus.json")
        let data = try Data(contentsOf: corpusURL)
        let corpus = try JSONDecoder().decode(CorpusFile.self, from: data)
        XCTAssertGreaterThanOrEqual(corpus.cases.count, 10)

        for item in corpus.cases {
            let ctx = TextFieldContext(
                beforeCursor: "",
                target: AppTarget(
                    bundleIdentifier: item.bundleID,
                    appName: item.appName,
                    domain: item.domain
                ),
                placeholder: item.placeholder,
                traits: TextFieldTraits(isWebField: item.isWebField)
            )
            let decision = PrefillCompatibility.decision(for: ctx, excludedApps: [])
            XCTAssertEqual(decision.shouldSuggest, item.expectSuggest, "Failed suggest gate on \(item.id)")
            XCTAssertEqual(decision.allowsLearning, item.expectLearn, "Failed learn gate on \(item.id)")
        }
    }

    func testSmartKeybindingPolicyPreventsMidSentenceSpaceMisfire() {
        // Empty field: Space and Return accept, Tab cycles.
        XCTAssertEqual(
            KeybindingPolicy.resolve(keyCode: KeybindingPolicy.keySpace, shift: false, hasModifiers: false, mode: .smart, fieldIsEmpty: true, atEndOfLine: true),
            .accept
        )
        XCTAssertEqual(
            KeybindingPolicy.resolve(keyCode: KeybindingPolicy.keyReturn, shift: false, hasModifiers: false, mode: .smart, fieldIsEmpty: true, atEndOfLine: true),
            .accept
        )
        XCTAssertEqual(
            KeybindingPolicy.resolve(keyCode: KeybindingPolicy.keyTab, shift: false, hasModifiers: false, mode: .smart, fieldIsEmpty: true, atEndOfLine: true),
            .next
        )

        // Non-empty field: Space and Right-Arrow pass through; Return accepts a visible suggestion.
        XCTAssertEqual(
            KeybindingPolicy.resolve(keyCode: KeybindingPolicy.keySpace, shift: false, hasModifiers: false, mode: .smart, fieldIsEmpty: false, atEndOfLine: true),
            .passThrough
        )
        XCTAssertEqual(
            KeybindingPolicy.resolve(keyCode: KeybindingPolicy.keyReturn, shift: false, hasModifiers: false, mode: .smart, fieldIsEmpty: false, atEndOfLine: true),
            .accept
        )
        XCTAssertEqual(
            KeybindingPolicy.resolve(keyCode: KeybindingPolicy.keyRightArrow, shift: false, hasModifiers: false, mode: .smart, fieldIsEmpty: false, atEndOfLine: true),
            .passThrough
        )
        XCTAssertEqual(
            KeybindingPolicy.resolve(keyCode: KeybindingPolicy.keyRightArrow, shift: false, hasModifiers: false, mode: .smart, fieldIsEmpty: true, atEndOfLine: true),
            .passThrough
        )

        // Tab-accept mode: Tab accepts, Down/Up cycle.
        XCTAssertEqual(
            KeybindingPolicy.resolve(keyCode: KeybindingPolicy.keyTab, shift: false, hasModifiers: false, mode: .tabAccept, fieldIsEmpty: false, atEndOfLine: true),
            .accept
        )
        XCTAssertEqual(
            KeybindingPolicy.resolve(keyCode: KeybindingPolicy.keyDownArrow, shift: false, hasModifiers: false, mode: .tabAccept, fieldIsEmpty: false, atEndOfLine: true),
            .next
        )
    }

    func testEnterAcceptsAcrossModesAndPreservesModifiedEnter() {
        for mode in AcceptMode.allCases {
            for key in [KeybindingPolicy.keyReturn, KeybindingPolicy.keyEnter] {
                for (shift, modifiers, expected) in [(false, false, KeyAction.accept), (true, false, .passThrough), (false, true, .passThrough)] {
                    XCTAssertEqual(KeybindingPolicy.resolve(
                        keyCode: key, shift: shift, hasModifiers: modifiers, mode: mode,
                        fieldIsEmpty: false, atEndOfLine: true
                    ), expected)
                }
            }
        }
    }

    func testPrewarmCacheStoresExpiresAndInvalidatesCleanly() {
        let cache = PrewarmCache(ttl: 60)
        let key = PrewarmKey(bundleID: "com.tinyspeck.slackmacgap", windowTitle: "#general")
        let t0 = Date(timeIntervalSince1970: 2_000_000)

        XCTAssertTrue(PrewarmCache.isPrewarmCandidate(bundleID: "com.tinyspeck.slackmacgap", url: nil))
        XCTAssertTrue(PrewarmCache.isPrewarmCandidate(bundleID: "com.google.Chrome", url: "https://mail.google.com/mail/u/0/#inbox"))
        XCTAssertFalse(PrewarmCache.isPrewarmCandidate(bundleID: "com.apple.dt.Xcode", url: nil))

        cache.store(key: key, suggestions: ["Sounds good!", "On it."], source: "anthropic", screenText: "Can you ship this?", now: t0)
        XCTAssertEqual(cache.lookup(key: key, now: t0.addingTimeInterval(30))?.suggestions, ["Sounds good!", "On it."])
        XCTAssertNil(cache.lookup(key: key, now: t0.addingTimeInterval(65)))

        cache.store(key: key, suggestions: ["Yes"], source: "anthropic", screenText: "Ok?", now: t0)
        cache.invalidate(key: key)
        XCTAssertNil(cache.lookup(key: key, now: t0))
    }

    func testTelemetrySummaryComputesAcceptRateAndPercentiles() {
        let events: [TelemetryEvent] = [
            TelemetryEvent(kind: .shown, source: "jev", bundleID: "com.google.Chrome", latencyMs: 140, suggestionCount: 3),
            TelemetryEvent(kind: .accepted, source: "jev", bundleID: "com.google.Chrome", latencyMs: 140, suggestionCount: 3, acceptedIndex: 0),
            TelemetryEvent(kind: .shown, source: "prewarm", bundleID: "com.tinyspeck.slackmacgap", latencyMs: 1, suggestionCount: 3),
            TelemetryEvent(kind: .accepted, source: "prewarm", bundleID: "com.tinyspeck.slackmacgap", latencyMs: 1, suggestionCount: 3, acceptedIndex: 1),
            TelemetryEvent(kind: .shown, source: "anthropic", bundleID: "com.apple.MobileSMS", latencyMs: 1500, suggestionCount: 3),
            TelemetryEvent(kind: .dismissed, source: "anthropic", bundleID: "com.apple.MobileSMS", latencyMs: 1500, suggestionCount: 3),
            TelemetryEvent(kind: .shown, source: "anthropic", bundleID: "com.apple.Notes", latencyMs: 2000, suggestionCount: 2),
            TelemetryEvent(kind: .typedOver, source: "anthropic", bundleID: "com.apple.Notes", latencyMs: 2000, suggestionCount: 2),
        ]
        let summary = TelemetrySummary.compute(from: events)
        XCTAssertEqual(summary.shown, 4)
        XCTAssertEqual(summary.accepted, 2)
        XCTAssertEqual(summary.dismissed, 1)
        XCTAssertEqual(summary.typedOver, 1)
        XCTAssertEqual(summary.acceptRate, 0.5, accuracy: 0.001)
        XCTAssertEqual(summary.p50BySource["jev"], 140)
        XCTAssertEqual(summary.p50BySource["prewarm"], 1)
    }
}
