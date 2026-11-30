import Foundation
import PrefillBridge
import XCTest

final class ChatCodecTests: XCTestCase {
    func testBothProvidersGetConversationAndContext() throws {
        let history = [ChatMessage(role: "user", text: "Hi"), ChatMessage(role: "assistant", text: "Hey"), ChatMessage(role: "user", text: "What now?")]
        for anthropic in [true, false] {
            let body = ChatCodec.body(model: "test", anthropic: anthropic, history: history, context: "Editing a draft", proactive: false)
            let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
            XCTAssertEqual(messages.last?["role"], "user")
            XCTAssertTrue(messages.last?["content"]?.contains("Editing a draft") == true)
            XCTAssertTrue(messages.last?["content"]?.contains("What now?") == true)
            XCTAssertEqual(messages.filter { $0["role"] == "assistant" }.count, 1)
            XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: body))
        }
    }

    func testProactiveCheckCanStaySilentAndDoesNotMutateHistory() throws {
        let history = [ChatMessage(role: "assistant", text: "Earlier idea")]
        let body = ChatCodec.body(model: "test", anthropic: true, history: history, context: "New activity", proactive: true)
        XCTAssertTrue((body["system"] as? String)?.contains("[SILENT]") == true)
        XCTAssertEqual((body["messages"] as? [[String: String]])?.first?["role"], "user")
        XCTAssertEqual(history.count, 1)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertTrue(messages[0]["content"]?.contains("Earlier idea") == true)
        XCTAssertTrue((body["system"] as? String)?.contains("invested in their success") == true)
    }

    func testBillingErrorExplainsCreditsInsteadOfProviderSettings() {
        let data = Data(#"{"error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#.utf8)
        XCTAssertThrowsError(try ChatCodec.parse(data, anthropic: true, status: 400)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Plans & Billing"))
            XCTAssertFalse(error.localizedDescription.contains("provider settings"))
        }
    }

    func testParsesProviderTextAndRejectsErrorsAndEmptyResponses() throws {
        let anthropic = Data(#"{"content":[{"type":"text","text":"Hello"},{"type":"text","text":"there"}]}"#.utf8)
        XCTAssertEqual(try ChatCodec.parse(anthropic, anthropic: true, status: 200), "Hello\nthere")
        let openAI = Data(#"{"choices":[{"message":{"content":"Hi"}}]}"#.utf8)
        XCTAssertEqual(try ChatCodec.parse(openAI, anthropic: false, status: 200), "Hi")
        XCTAssertThrowsError(try ChatCodec.parse(openAI, anthropic: false, status: 401))
        XCTAssertThrowsError(try ChatCodec.parse(Data("{}".utf8), anthropic: true, status: 200))
        let saved = try JSONEncoder().encode([ChatMessage(role: "user", text: "Remember")])
        XCTAssertEqual(try JSONDecoder().decode([ChatMessage].self, from: saved).first?.text, "Remember")
    }
}
