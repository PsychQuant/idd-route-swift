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
        XCTAssertEqual(BackfillParser.inferAgent(branchName: "codex/foo-bar"), "codex-xhigh")
        XCTAssertEqual(BackfillParser.inferAgent(branchName: "feature/something-codex-related"), "codex-xhigh")
        XCTAssertEqual(BackfillParser.inferAgent(branchName: "fix/something"), "claude")
        XCTAssertEqual(BackfillParser.inferAgent(branchName: nil), "claude")
    }

    func testBackfilledRecordsMatchTheNeutralCandidates() {
        // The candidates idd-diagnose passes for a side without a recorded model
        // (PsychQuant/issue-driven-development#950).
        let now = Date()
        let branches: [String?] = ["codex/one", "idd/2-two", nil]
        let decisions = branches.flatMap { branch in
            (1...5).map { n in
                RoutingDecision(
                    ts: now, issueNumber: n, issueRepo: "owner/repo",
                    agent: BackfillParser.inferAgent(branchName: branch), agentVersionResolved: nil,
                    complexity: .simple, scopeFiles: 1, scopeLOC: 0, scopeSignals: [],
                    roundTrips: 1, verifyBlocking: 0, verifyMedium: 0, verifyLow: 0, followupsSpawned: 0,
                    outcome: .merged, outcomeTs: now, recordedBy: "backfill-cli"
                )
            }
        }
        let rec = RecommendationEngine(now: now).recommend(
            candidates: ["codex-xhigh", "claude"], complexity: .simple,
            scopeLOCEstimate: 0, signals: [], decisions: decisions
        )
        XCTAssertFalse(rec.fallbackUsed)
        XCTAssertEqual(rec.candidates.map(\.n), [5, 10])
    }
}
