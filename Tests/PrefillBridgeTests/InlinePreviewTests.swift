import AutocompleteCore
import Foundation
import PrefillBridge
import XCTest

final class InlinePreviewTests: XCTestCase {
    func testSearchFieldDetectionPreventsPrewarmIntoMailAndGmailSearch() {
        XCTAssertTrue(FieldClassifier.isSearchField(role: "AXSearchField", subrole: nil, labels: [], placeholder: nil))
        XCTAssertTrue(FieldClassifier.isSearchField(role: "AXTextField", subrole: "AXSearchField", labels: [], placeholder: nil))
        XCTAssertTrue(FieldClassifier.isSearchField(role: "AXTextField", subrole: nil, labels: ["Search mail"], placeholder: nil))
        XCTAssertTrue(FieldClassifier.isSearchField(role: "AXTextField", subrole: nil, labels: ["Ask Gmail"], placeholder: nil))

        XCTAssertFalse(FieldClassifier.isReplyComposeField(
            role: "AXTextField",
            subrole: "AXSearchField",
            labels: ["Search"],
            placeholder: "Search",
            inBrowserChrome: false
        ))
        XCTAssertFalse(FieldClassifier.isReplyComposeField(
            role: "AXTextField",
            subrole: nil,
            labels: ["Search mail"],
            placeholder: "Search mail",
            inBrowserChrome: false
        ))
        XCTAssertTrue(FieldClassifier.isReplyComposeField(
            role: "AXTextArea",
            subrole: nil,
            labels: ["Message to general"],
            placeholder: "Message #general",
            inBrowserChrome: false
        ))
    }

    func testCursorIntegratedTerminalIsBlocked() {
        let ctx = TextFieldContext(
            beforeCursor: "",
            target: AppTarget(bundleIdentifier: "com.todesktop.230313mzl4w4u92", appName: "Cursor"),
            labels: ["Terminal 2, zsh Run the command: Toggle Screen Reader Accessibility Mode"]
        )
        let decision = PrefillCompatibility.decision(for: ctx, excludedApps: [])
        XCTAssertFalse(decision.shouldSuggest)
        XCTAssertFalse(decision.allowsLearning)
    }

    func testSingleLineSanitizationStripsNewlinesToPreventAutoSubmit() {
        XCTAssertEqual(FieldClassifier.sanitize("flight confirmation\n", isSingleLine: true), "flight confirmation")
        XCTAssertEqual(FieldClassifier.sanitize("line1\r\nline2", isSingleLine: true), "line1 line2")
        XCTAssertEqual(FieldClassifier.sanitize("line1\nline2", isSingleLine: false), "line1\nline2")
    }

    func testSpaceAcceptAppendsTrailingSpaceForTypingButNotURLsOrEmails() {
        // Space accept appends one space so the user can immediately keep typing.
        XCTAssertEqual(
            FieldClassifier.textForAcceptance("youtube tv", viaSpace: true, inBrowserChrome: false),
            "youtube tv "
        )
        XCTAssertEqual(
            FieldClassifier.textForAcceptance("Sounds good!", viaSpace: true, inBrowserChrome: false),
            "Sounds good! "
        )
        // Doesn't double an existing trailing space.
        XCTAssertEqual(
            FieldClassifier.textForAcceptance("hello ", viaSpace: true, inBrowserChrome: false),
            "hello "
        )
        // Non-space accept (e.g. click or Tab) leaves text untouched.
        XCTAssertEqual(
            FieldClassifier.textForAcceptance("youtube tv", viaSpace: false, inBrowserChrome: false),
            "youtube tv"
        )
        // Never appends a trailing space in browser address bar, URLs, or emails.
        XCTAssertEqual(
            FieldClassifier.textForAcceptance("github.com", viaSpace: true, inBrowserChrome: true),
            "github.com"
        )
        XCTAssertEqual(
            FieldClassifier.textForAcceptance("https://linear.app/inbox", viaSpace: true, inBrowserChrome: false),
            "https://linear.app/inbox"
        )
        XCTAssertEqual(
            FieldClassifier.textForAcceptance("grace@example.com", viaSpace: true, inBrowserChrome: false),
            "grace@example.com"
        )
        XCTAssertEqual(
            FieldClassifier.textForAcceptance("grace", viaSpace: true, inBrowserChrome: false, descriptors: ["label": "Email address"]),
            "grace"
        )
    }

    func testLegacyInlinePresentationModeDecodesToGhost() throws {
        let decoded = try JSONDecoder().decode(PresentationMode.self, from: Data("\"inline\"".utf8))
        XCTAssertEqual(decoded, .ghost)
    }

    func testFieldColorSamplerComputesMedianIgnoringOutliersAndLuminance() {
        // 8 light-gray Gmail search bar pixels (#E9EEF6 = 233, 238, 246) + 1 dark stray cursor pixel.
        var rgba: [UInt8] = [0, 0, 0, 255]
        for _ in 0..<8 {
            rgba += [233, 238, 246, 255]
        }
        let sampled = FieldColorSampler.medianColor(fromRGBA: rgba, pixelCount: 9)
        XCTAssertNotNil(sampled)
        XCTAssertEqual(sampled!.red, 233.0 / 255.0, accuracy: 0.01)
        XCTAssertTrue(sampled!.isLight)
        XCTAssertLessThan(sampled!.ghostTextWhite, 0.5)

        // Dark Slack input box (#1A1D21 = 26, 29, 33) -> light ghost text.
        var dark: [UInt8] = []
        for _ in 0..<9 {
            dark += [26, 29, 33, 255]
        }
        let darkSampled = FieldColorSampler.medianColor(fromRGBA: dark, pixelCount: 9)
        XCTAssertNotNil(darkSampled)
        XCTAssertEqual(darkSampled!.red, 26.0 / 255.0, accuracy: 0.01)
        XCTAssertFalse(darkSampled!.isLight)
        XCTAssertGreaterThan(darkSampled!.ghostTextWhite, 0.5)
    }

    func testGhostTextContrastAcrossGrayscale() {
        for channel in 0...255 {
            let value = Double(channel) / 255
            let sample = SampledFieldColor(red: value, green: value, blue: value)
            let luminance = sample.relativeLuminance
            let ratio = sample.ghostTextWhite == 0 ? (luminance + 0.05) / 0.05 : 1.05 / (luminance + 0.05)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "Gray level \(channel)")
        }
    }

    func testContainerLayoutSelectsComposerWrapperAndExpandsWithoutSwallowingWindow() {
        let slackField = CGRect(x: 260, y: 76, width: 760, height: 40)
        let slackComposer = CGRect(x: 256, y: 36, width: 768, height: 118)
        let slackWindow = CGRect(x: 0, y: 0, width: 1440, height: 900)

        let chosen = ContainerLayout.selectEnclosingContainer(
            fieldRect: slackField,
            ancestorRects: [slackComposer, slackWindow]
        )
        XCTAssertEqual(chosen, slackComposer)

        let screen = CGRect(x: 0, y: 25, width: 1440, height: 875)
        // Short suggestion fits 1:1 inside the exact Slack composer rect.
        let exact = ContainerLayout.takeoverFrame(containerRect: slackComposer, measuredTextHeight: 20, visibleScreenFrame: screen)
        XCTAssertEqual(exact, slackComposer)

        // Long 6-line suggestion expands upward from Slack's bottom edge cleanly.
        let expanded = ContainerLayout.takeoverFrame(containerRect: slackComposer, measuredTextHeight: 140, visibleScreenFrame: screen)
        XCTAssertEqual(expanded.minY, slackComposer.minY)
        XCTAssertGreaterThan(expanded.height, slackComposer.height)

        // Compact single-line search bar near top expands downward to include the integrated footer.
        let topSearch = CGRect(x: 300, y: 780, width: 520, height: 38)
        let topFrame = ContainerLayout.takeoverFrame(containerRect: topSearch, measuredTextHeight: 20, visibleScreenFrame: screen)
        XCTAssertEqual(topFrame.maxY, topSearch.maxY)
        XCTAssertGreaterThan(topFrame.height, topSearch.height)

        // Full-screen composer sitting below visibleFrame.minY (Dock inset) stays locked to containerRect.minY.
        let fullScreen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let dockVisible = CGRect(x: 0, y: 60, width: 1920, height: 989)
        let fullScreenComposer = CGRect(x: 260, y: 14, width: 760, height: 74)
        let locked = ContainerLayout.takeoverFrame(
            containerRect: fullScreenComposer,
            measuredTextHeight: 20,
            visibleScreenFrame: dockVisible,
            fullScreenFrame: fullScreen
        )
        XCTAssertEqual(locked.minY, fullScreenComposer.minY)
    }
}
