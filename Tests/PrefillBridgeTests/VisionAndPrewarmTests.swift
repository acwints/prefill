import CoreGraphics
import ImageIO
import Foundation
import PrefillBridge
import XCTest

final class VisionAndPrewarmTests: XCTestCase {
    func testSingleflightCoalescesInFlightPrewarmWaiters() async {
        let cache = PrewarmCache(ttl: 60, maxEntries: 12, maxSpeculationsPerMinute: 10)
        let key = PrewarmKey(bundleID: "com.t3tools.t3code", windowTitle: "Prefill", fieldKey: "reply")

        XCTAssertTrue(cache.beginInFlight(key: key, screenText: "Build complete"))
        // Duplicate beginInFlight while active returns false so we never fire duplicate API calls.
        XCTAssertFalse(cache.beginInFlight(key: key, screenText: "Build complete"))
        XCTAssertEqual(cache.firstInFlightKey(in: [key]), key)

        async let waiter1 = cache.awaitInFlight(key: key)
        async let waiter2 = cache.awaitInFlight(key: key)

        // Yield briefly so both continuations attach, then resolve the singleflight slot.
        try? await Task.sleep(nanoseconds: 25_000_000)
        cache.completeInFlight(
            key: key,
            suggestions: ["Ship it!", "Let's test this next."],
            source: "prewarm",
            screenText: "Build complete"
        )

        let (r1, r2) = await (waiter1, waiter2)
        XCTAssertEqual(r1?.suggestions, ["Ship it!", "Let's test this next."])
        XCTAssertEqual(r2?.suggestions, ["Ship it!", "Let's test this next."])
        XCTAssertNil(cache.firstInFlightKey(in: [key]))
        XCTAssertEqual(cache.lookup(key: key)?.suggestions, ["Ship it!", "Let's test this next."])
    }

    func testDraftFinishedAfterTheUserRepliedIsDropped() {
        let cache = PrewarmCache(ttl: 60, maxEntries: 12, maxSpeculationsPerMinute: 10)
        let key = PrewarmKey(bundleID: "com.apple.MobileSMS", windowTitle: "Grace", fieldKey: "reply")
        XCTAssertTrue(cache.beginInFlight(key: key, screenText: "Lunch?"))
        cache.invalidateWindow(bundleID: key.bundleID, windowTitle: key.windowTitle)
        cache.completeInFlight(key: key, suggestions: ["Sure!"], source: "prewarm", screenText: "Lunch?")
        XCTAssertNil(cache.lookupFirst(keys: [key]))
    }

    func testSpeculationBudgetCapsRequestsPerMinute() {
        let cache = PrewarmCache(ttl: 60, maxEntries: 12, maxSpeculationsPerMinute: 3)
        let t0 = Date(timeIntervalSince1970: 3_000_000)

        XCTAssertTrue(cache.consumeSpeculationBudget(now: t0))
        XCTAssertTrue(cache.consumeSpeculationBudget(now: t0.addingTimeInterval(5)))
        XCTAssertTrue(cache.consumeSpeculationBudget(now: t0.addingTimeInterval(10)))
        XCTAssertFalse(cache.consumeSpeculationBudget(now: t0.addingTimeInterval(15)))

        // After 61 seconds, the first slot expires and budget opens back up.
        XCTAssertTrue(cache.consumeSpeculationBudget(now: t0.addingTimeInterval(61)))
    }

    func testHoverProximityDetectsApproachHaloAndPrefersClosestEmptyField() {
        let searchField = DiscoveredField(
            role: "AXSearchField",
            label: "Search mail",
            cocoaRect: CGRect(x: 200, y: 800, width: 400, height: 36),
            isEmpty: true
        )
        let filledField = DiscoveredField(
            role: "AXTextField",
            label: "Subject",
            cocoaRect: CGRect(x: 200, y: 600, width: 400, height: 32),
            isEmpty: false
        )
        let replyField = DiscoveredField(
            role: "AXTextArea",
            label: "Message Body",
            cocoaRect: CGRect(x: 200, y: 200, width: 500, height: 120),
            isEmpty: true
        )
        let fields = [searchField, filledField, replyField]

        // 40pt below the search bar (inside 56pt halo) triggers pre-warm before click lands!
        XCTAssertEqual(
            HoverProximity.hoveredField(mouseCocoa: CGPoint(x: 350, y: 760), fields: fields, halo: 56),
            searchField
        )
        // Inside non-empty field stays silent.
        XCTAssertNil(
            HoverProximity.hoveredField(mouseCocoa: CGPoint(x: 350, y: 615), fields: fields, halo: 56)
        )
        // Far away in neutral reading area stays nil.
        XCTAssertNil(
            HoverProximity.hoveredField(mouseCocoa: CGPoint(x: 900, y: 500), fields: fields, halo: 56)
        )
        // Approaching reply box from above triggers reply pre-warm.
        XCTAssertEqual(
            HoverProximity.hoveredField(mouseCocoa: CGPoint(x: 400, y: 355), fields: fields, halo: 56),
            replyField
        )
    }

    func testExpandedPrewarmCandidatesIncludeAIChatAndComposers() {
        XCTAssertTrue(PrewarmCache.isPrewarmCandidate(bundleID: "com.anthropic.claudefordesktop", url: nil))
        XCTAssertTrue(PrewarmCache.isPrewarmCandidate(bundleID: "com.t3tools.t3code", url: nil))
        XCTAssertTrue(PrewarmCache.isPrewarmCandidate(bundleID: "ai.won.code", url: nil))
        XCTAssertTrue(PrewarmCache.isPrewarmCandidate(bundleID: "com.google.Chrome", url: "https://claude.ai/chat/123"))
        XCTAssertTrue(PrewarmCache.isPrewarmCandidate(bundleID: "com.google.Chrome", url: "https://github.com/org/repo/pull/1"))
        XCTAssertFalse(PrewarmCache.isPrewarmCandidate(bundleID: "com.google.Chrome", url: "https://x.com/search?q=test"))
        XCTAssertFalse(PrewarmCache.isPrewarmCandidate(bundleID: "com.apple.dt.Xcode", url: nil))

        // Active "Working:" AI agent windows skip prewarming until the agent finishes.
        let compose = DiscoveredField(role: "AXTextArea", label: "Message", placeholder: "Ask anything...", cocoaRect: CGRect(x: 100, y: 100, width: 600, height: 60), isEmpty: true)
        XCTAssertNil(PrewarmCache.selectFieldToPrewarm(
            bundleID: "ai.won.code",
            windowTitle: "Working: Score AI Engineer Candidates - won",
            url: nil,
            text: "Running tools...",
            fields: [compose]
        ))
        XCTAssertEqual(PrewarmCache.selectFieldToPrewarm(
            bundleID: "ai.won.code",
            windowTitle: "Score AI Engineer Candidates - won",
            url: nil,
            text: "Done!",
            fields: [compose]
        ), compose)
    }

    func testVisionImageProcessorEncodesAndHashesClipboardImagesDeterministically() throws {
        let width = 1600
        let height = 1000
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(ctx.makeImage())

        let jpeg = try XCTUnwrap(VisionImageProcessor.encodeVisionJPEG(image, maxDimension: 800))
        XCTAssertGreaterThan(jpeg.count, 100)
        XCTAssertEqual(VisionImageProcessor.fingerprint(of: jpeg), VisionImageProcessor.fingerprint(of: jpeg))
        XCTAssertEqual(VisionImageProcessor.fingerprint(of: jpeg).count, 24)

        let prepared = try XCTUnwrap(VisionImageProcessor.prepareClipboardImage(jpeg, maxDimension: 512))
        XCTAssertEqual(prepared.hash, VisionImageProcessor.fingerprint(of: jpeg))
        XCTAssertGreaterThan(prepared.jpeg.count, 100)
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(prepared.jpeg as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        XCTAssertLessThanOrEqual(max(decoded.width, decoded.height), 512)
    }
}
