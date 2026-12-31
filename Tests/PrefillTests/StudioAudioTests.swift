import XCTest
@testable import Prefill

@MainActor
final class StudioAudioTests: XCTestCase {
    /// Stands in for Apple's recognizer: it answers only when the test says so.
    @MainActor private final class Recognizer {
        var micOpen = false
        var session: StudioAudio.Session?
        var finish: (() -> Void)?

        func listen(_ session: StudioAudio.Session) async throws {
            try session.open { self.micOpen = false }
            micOpen = true
            self.session = session
            await withCheckedContinuation { done in finish = { done.resume() } }
        }
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    func testStopReleasesTheMicAtOnceAndKeepsTheFinalWords() async throws {
        let recognizer = Recognizer()
        let audio = StudioAudio(finishLimit: .seconds(30), listen: recognizer.listen)
        var heard: [String] = []
        audio.onTranscript = { heard.append($0) }
        audio.start()
        await settle()
        XCTAssertTrue(recognizer.micOpen)
        let session = try XCTUnwrap(recognizer.session)
        session.heard("see you", isFinal: false)

        audio.stop()
        XCTAssertFalse(recognizer.micOpen)
        XCTAssertEqual(heard, [])
        session.heard("see you on Friday", isFinal: true)
        recognizer.finish?()
        await settle()
        XCTAssertEqual(heard, ["see you on Friday"])
    }

    func testStopKeepsUnfinishedWordsWhenTheRecognizerNeverAnswers() async throws {
        let recognizer = Recognizer()
        let audio = StudioAudio(finishLimit: .milliseconds(20), listen: recognizer.listen)
        var heard: [String] = []
        let delivered = expectation(description: "words delivered")
        audio.onTranscript = { heard.append($0); delivered.fulfill() }
        audio.start()
        await settle()
        let session = try XCTUnwrap(recognizer.session)
        session.heard("see you", isFinal: false)
        audio.stop()
        await fulfillment(of: [delivered], timeout: 5)
        session.heard("see you on Friday", isFinal: true)
        recognizer.finish?()
        await settle()
        XCTAssertEqual(heard, ["see you"])
    }

    func testARunStillFinishingLeavesTheNextOneListening() async {
        let first = Recognizer(), second = Recognizer()
        var runs = [first, second]
        let audio = StudioAudio(finishLimit: .seconds(30)) { try await runs.removeFirst().listen($0) }
        audio.start()
        await settle()
        audio.stop()
        audio.start()
        await settle()
        first.finish?()
        await settle()
        XCTAssertTrue(second.micOpen)
        audio.stop()
        XCTAssertFalse(second.micOpen)
        second.finish?()
    }

    func testStopBeforeTheMicOpensKeepsItClosed() async {
        let recognizer = Recognizer()
        let audio = StudioAudio(listen: recognizer.listen)
        audio.start()
        audio.stop()
        await settle()
        XCTAssertFalse(recognizer.micOpen)
        XCTAssertNil(recognizer.session)
    }
}
