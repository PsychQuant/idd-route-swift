import XCTest
@testable import IDDRoute

final class BackfillParserTests: XCTestCase {
    func testNonVerifyCommentReturnsNil() {
        let body = "Just some random comment, not a verify report."
        XCTAssertNil(BackfillParser.parse(body))
    }

    func testParsesPRModeVerifyReport() {
        let body = """
        ## Verify Report — PR #111

        ### Aggregate
        FAIL — 2 blocking, 1 follow-up

        ### Findings
        | # | Severity | Finding | Source | Action |
        |---|----------|---------|--------|--------|
        | 1 | P1 | foo | team:logic | Blocking |
        | 2 | P1 | bar | team:codex | Blocking |
        | 3 | P3 | baz | team:security | Follow-up |
        """
        let parsed = BackfillParser.parse(body)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.blocking, 2)
        XCTAssertEqual(parsed?.low, 1)
        XCTAssertEqual(parsed?.followupsSpawned, 1)
    }

    func testParsesIssueModeVerify() {
        let body = """
        ## Verify: #98

        | # | Severity | Finding | Source |
        |---|----------|---------|--------|
        | 1 | P2 | one | team:regression |
        | 2 | MEDIUM | two | team:logic |
        """
        let parsed = BackfillParser.parse(body)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.medium, 2)
    }

    func testInferAgentFromBranchPrefix() {
        XCTAssertEqual(BackfillParser.inferAgent(branchName: "codex/foo-bar"), "codex-gpt-5.5-xhigh")
        XCTAssertEqual(BackfillParser.inferAgent(branchName: "feature/something-codex-related"), "codex-gpt-5.5-xhigh")
        XCTAssertEqual(BackfillParser.inferAgent(branchName: "fix/something"), "claude-opus-4.7")
        XCTAssertEqual(BackfillParser.inferAgent(branchName: nil), "claude-opus-4.7")
    }
}
