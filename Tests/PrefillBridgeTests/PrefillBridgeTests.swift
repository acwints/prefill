import AppKit
import AutocompleteCore
import PrefillBridge
import TextInsertion
import XCTest

final class PrefillBridgeTests: XCTestCase {
    func testBrowserChromeURLBarIsAllowedInChromeAndSafari() {
        for bundleID in ["com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser"] {
            let ctx = TextFieldContext(
                beforeCursor: "",
                target: AppTarget(bundleIdentifier: bundleID, appName: "Browser", windowTitle: "New Tab", domain: nil),
                placeholder: "Search or enter website name",
                traits: TextFieldTraits(isWebField: false)
            )
            let decision = PrefillCompatibility.decision(for: ctx, excludedApps: [])
            XCTAssertTrue(decision.shouldSuggest, "Expected URL bar to be enabled for \(bundleID)")
            XCTAssertTrue(decision.isBrowserChrome)
        }
    }

    func testUserExcludedBrowserStillBlocksURLBar() {
        let ctx = TextFieldContext(
            beforeCursor: "",
            target: AppTarget(bundleIdentifier: "com.google.Chrome", appName: "Chrome"),
            traits: TextFieldTraits(isWebField: false)
        )
        let decision = PrefillCompatibility.decision(for: ctx, excludedApps: ["com.google.Chrome"])
        XCTAssertFalse(decision.shouldSuggest)
        XCTAssertFalse(decision.allowsLearning)
    }

    func testPasswordManagersAndSensitiveFieldsAreBlocked() {
        let onePassword = TextFieldContext(
            beforeCursor: "",
            target: AppTarget(bundleIdentifier: "com.1password.1password", appName: "1Password")
        )
        XCTAssertFalse(PrefillCompatibility.decision(for: onePassword, excludedApps: []).shouldSuggest)

        let applePasswords = TextFieldContext(
            beforeCursor: "",
            target: AppTarget(bundleIdentifier: "com.apple.Passwords", appName: "Passwords")
        )
        XCTAssertFalse(PrefillCompatibility.decision(for: applePasswords, excludedApps: []).shouldSuggest)

        let otpField = TextFieldContext(
            beforeCursor: "",
            target: AppTarget(bundleIdentifier: "com.google.Chrome", appName: "Chrome", domain: "example.com"),
            placeholder: "Enter verification code",
            traits: TextFieldTraits(isWebField: true)
        )
        let otpDecision = PrefillCompatibility.decision(for: otpField, excludedApps: [])
        XCTAssertFalse(otpDecision.shouldSuggest)
        XCTAssertFalse(otpDecision.allowsLearning)

        let segmentedOTPField = TextFieldContext(
            beforeCursor: "",
            target: AppTarget(bundleIdentifier: "com.google.Chrome", appName: "Chrome", domain: "example.com"),
            placeholder: "Enter digit",
            labels: ["Digit 1 of 4"],
            traits: TextFieldTraits(isWebField: true)
        )
        let segmentedDecision = PrefillCompatibility.decision(for: segmentedOTPField, excludedApps: [])
        XCTAssertFalse(segmentedDecision.shouldSuggest)
        XCTAssertFalse(segmentedDecision.allowsLearning)
    }

    func testSuffixOverlapFilterDropsAndTruncatesDuplicatingSuggestions() {
        let ctx = TextFieldContext(
            beforeCursor: "See the g",
            afterCursor: "ithub repo for Prefill.",
            target: AppTarget(bundleIdentifier: "com.apple.Notes", appName: "Notes")
        )
        let filtered = PrefillCompatibility.filterSuggestions(
            [
                "ithub repo for Prefill.",
                "reat github repo for Prefill.",
                "uide"
            ],
            context: ctx
        )
        XCTAssertEqual(filtered, ["reat g", "uide"])
    }

    func testInsertionPlanUsesZeroClipboardTypingForShortSingleLineAndPasteForLongOrDocs() {
        let gmailCtx = TextFieldContext(
            beforeCursor: "",
            target: AppTarget(bundleIdentifier: "com.google.Chrome", appName: "Chrome", domain: "mail.google.com"),
            traits: TextFieldTraits(isWebField: true)
        )
        // Short single-line suggestion in Gmail (e.g. "youtube tv") uses Unicode injection — never touches clipboard!
        let shortGmailPlan = PrefillCompatibility.insertionPlan(for: "youtube tv", context: gmailCtx, excludedApps: [])
        XCTAssertEqual(shortGmailPlan.strategy, .chunkedStringInjection(size: 8))

        // Long / multi-line email reply in Gmail uses pasteAndMatchStyle.
        let longReply = "Hi Alex,\nThanks for sending that over—I'll review it this afternoon and get back to you before 5pm."
        let longGmailPlan = PrefillCompatibility.insertionPlan(for: longReply, context: gmailCtx, excludedApps: [])
        XCTAssertEqual(longGmailPlan.strategy, .pasteAndMatchStyle)

        let slackCtx = TextFieldContext(
            beforeCursor: "",
            target: AppTarget(bundleIdentifier: "com.tinyspeck.slackmacgap", appName: "Slack")
        )
        let shortPlan = PrefillCompatibility.insertionPlan(for: "Sounds good!", context: slackCtx, excludedApps: [])
        XCTAssertEqual(shortPlan.strategy, .chunkedStringInjection(size: 8))

        let multilinePlan = PrefillCompatibility.insertionPlan(for: "Line 1\nLine 2", context: slackCtx, excludedApps: [])
        XCTAssertEqual(multilinePlan.strategy, .pasteboardPaste)

        let docsCtx = TextFieldContext(
            beforeCursor: "Hello ",
            target: AppTarget(bundleIdentifier: "com.google.Chrome", appName: "Chrome", domain: "docs.google.com"),
            traits: TextFieldTraits(isWebField: true)
        )
        let docsPlan = PrefillCompatibility.insertionPlan(for: "world", context: docsCtx, excludedApps: [])
        XCTAssertEqual(docsPlan.strategy, .pasteAndMatchStyle)
        XCTAssertTrue(docsPlan.backspaceAfterPaste)
    }

    func testTransientPasteboardRestoresUnlessExternallyModified() {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        pb.clearContents()
        pb.setString("original", forType: .string)

        let wrapper = TransientSystemPasteboard(pasteboard: pb)
        wrapper.save()
        wrapper.write("inserted")
        XCTAssertEqual(pb.string(forType: .string), "inserted")
        XCTAssertNotNil(pb.pasteboardItems?.first?.string(forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")))
        wrapper.restore()
        XCTAssertEqual(pb.string(forType: .string), "original")

        // If the user copies something else before restore runs, do not clobber it.
        wrapper.save()
        wrapper.write("inserted-2")
        pb.clearContents()
        pb.setString("user-copied", forType: .string)
        wrapper.restore()
        XCTAssertEqual(pb.string(forType: .string), "user-copied")
    }
}
