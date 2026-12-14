// TokenAwareHistoryTests.swift — verifies the token-budgeted history window replacing
// the legacy `suffix(10)` cap in ChatService.

import XCTest
@testable import Zion

@MainActor
final class TokenAwareHistoryTests: XCTestCase {

    private func msg(_ content: String, role: ChatRole = .user) -> ChatMessage {
        ChatMessage(role: role, content: content)
    }

    // MARK: - Acceptance criteria coverage

    func test_windowedHistory_returns_recent_messages_under_budget() {
        // 20 messages × ~100 tokens each (350 chars / 3.5 = 100). Budget 1000 tokens.
        let msgs = (0..<20).map { msg("m\($0) " + String(repeating: "x", count: 350)) }
        let kept = ChatService.windowedHistory(msgs, available: 1000)
        XCTAssertLessThanOrEqual(kept.count, 10)
        XCTAssertEqual(kept.last?.content, msgs.last?.content, "Last kept message must be the newest")
    }

    func test_windowedHistory_preserves_chronological_order() {
        let msgs = (0..<5).map { msg("m\($0) " + String(repeating: "x", count: 50)) }
        let kept = ChatService.windowedHistory(msgs, available: 10_000)
        XCTAssertEqual(kept.map { $0.content }, msgs.map { $0.content })
    }

    func test_windowedHistory_includes_all_when_under_budget() {
        let msgs = (0..<5).map { _ in msg("small") }
        let kept = ChatService.windowedHistory(msgs, available: 10_000)
        XCTAssertEqual(kept.count, 5)
    }

    func test_windowedHistory_empty_input() {
        let kept = ChatService.windowedHistory([], available: 1000)
        XCTAssertTrue(kept.isEmpty)
    }

    func test_windowedHistory_zero_budget_returns_empty() {
        let msgs = (0..<3).map { _ in msg("hi") }
        let kept = ChatService.windowedHistory(msgs, available: 0)
        XCTAssertTrue(kept.isEmpty)
    }

    func test_windowedHistory_trims_to_fit_with_large_messages() {
        // 30 messages × ~1000 tokens each. Budget 3000 → at most 3 fit.
        let msgs = (0..<30).map { msg("m\($0) " + String(repeating: "x", count: 3500)) }
        let kept = ChatService.windowedHistory(msgs, available: 3000)
        XCTAssertLessThanOrEqual(kept.count, 4, "Got \(kept.count) messages")
    }

    // MARK: - Dead assistant turns stay out of the prompt

    func test_windowedHistory_drops_refusals_and_empty_answers() {
        let msgs = [
            msg("can you use mcps?"),
            msg("I'm sorry, but I can't assist with that request.", role: .assistant),
            msg("oi"),
            msg("", role: .assistant),
            msg("vc tem mcp?"),
            msg("Sim, o context-mode está instalado.", role: .assistant),
        ]
        let kept = ChatService.windowedHistory(msgs, available: 10_000)
        XCTAssertEqual(kept.map(\.content), ["can you use mcps?", "oi", "vc tem mcp?", "Sim, o context-mode está instalado."])
    }

    func test_cannedRefusal_only_matches_a_bare_refusal() {
        XCTAssertTrue(ChatService.isCannedRefusal("I\u{2019}m sorry, but I can\u{2019}t assist with that request."))
        XCTAssertTrue(ChatService.isCannedRefusal("I'm sorry, but I can"))
        XCTAssertFalse(ChatService.isCannedRefusal("I'm sorry, but I can't find that file. " + String(repeating: "Here is what I found instead. ", count: 10)))
        XCTAssertFalse(ChatService.isCannedRefusal("Sim, posso."))
    }

    func test_user_messages_are_never_dropped() {
        XCTAssertFalse(ChatService.isDeadAssistantTurn(msg("I'm sorry, but I can't assist with that request.")))
    }
}
