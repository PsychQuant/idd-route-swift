import XCTest
@testable import IDDRoute

/// Runs `recommend` from its parsed arguments through reading the stats
/// files, the per-repo run and the global retry (issue #1, verify report on
/// PR #2).
final class RecommendCommandTests: XCTestCase {
    var tmp: URL!

    override func setUp() {
        super.setUp()
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("idd-route-recommend-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmp)
        super.tearDown()
    }

    /// The issue's own scenario: the per-repo file is empty and the global
    /// mirror has 11 `in_review` records. Both runs fall back, and the global
    /// one was thrown away, so the output said "cold start" with `n: 0`.
    func testGlobalFallbackReportsTheGlobalRecords() throws {
        let perRepo = tmp.appendingPathComponent("repo.jsonl")
        try Data().write(to: perRepo)
        let global = tmp.appendingPathComponent("global.jsonl")
        let store = JSONLStore(url: global)
        for i in 0..<11 {
            try store.append(makeDecision(issueNumber: i, agent: "codex", outcome: .inReview))
        }

        let cmd = try IDDRoute.Recommend.parse([
            "--stats-file", perRepo.path,
            "--global-stats-file", global.path,
            "--complexity", "Simple",
            "--scope-loc-estimate", "120",
            "--candidates", "claude-opus-5-5,codex",
        ])
        let rec = try cmd.makeRecommendation().recommendation

        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertEqual(rec.dataSource, .staticHeuristic)
        XCTAssertEqual(rec.confidence, 0.5)
        XCTAssertEqual(rec.nDataPoints, 11)
        XCTAssertFalse(rec.reasoning.contains("cold start"), rec.reasoning)
        XCTAssertTrue(rec.reasoning.contains("in_review"), rec.reasoning)
        XCTAssertTrue(rec.reasoning.contains("global mirror"), rec.reasoning)
        let codexStat = try XCTUnwrap(rec.candidates.first { $0.agent == "codex" })
        XCTAssertEqual(codexStat.n, 11)
        XCTAssertNoThrow(try RoutingDecision.jsonEncoder.encode(rec))
    }

    /// A scored global result still replaces a per-repo fallback.
    func testScoredGlobalResultReplacesPerRepoFallback() throws {
        let perRepo = tmp.appendingPathComponent("missing.jsonl")
        let global = tmp.appendingPathComponent("global.jsonl")
        let store = JSONLStore(url: global)
        for i in 0..<5 {
            try store.append(makeDecision(issueNumber: i, agent: "codex", outcome: .merged))
        }

        let cmd = try IDDRoute.Recommend.parse([
            "--stats-file", perRepo.path,
            "--global-stats-file", global.path,
            "--complexity", "Simple",
            "--scope-loc-estimate", "120",
            "--candidates", "claude-opus-5-5,codex",
        ])
        let rec = try cmd.makeRecommendation().recommendation

        XCTAssertFalse(rec.fallbackUsed)
        XCTAssertEqual(rec.dataSource, .global)
        XCTAssertEqual(rec.recommended, "codex")
        XCTAssertTrue(rec.reasoning.hasSuffix("(sourced from global mirror)"), rec.reasoning)
    }

    /// A stats file with a line that is not UTF-8 is read with a warning,
    /// and `recommend` still answers from the other lines.
    func testNonUTF8LineIsAWarningNotAFailure() throws {
        let perRepo = tmp.appendingPathComponent("repo.jsonl")
        let store = JSONLStore(url: perRepo)
        for i in 0..<5 {
            try store.append(makeDecision(issueNumber: i, agent: "codex", outcome: .merged))
        }
        let handle = try FileHandle(forWritingTo: perRepo)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0xFF, 0xFE, 0x0A]))
        try handle.close()

        let cmd = try IDDRoute.Recommend.parse([
            "--stats-file", perRepo.path,
            "--complexity", "Simple",
            "--scope-loc-estimate", "120",
            "--candidates", "codex",
        ])
        let result = try cmd.makeRecommendation()

        XCTAssertFalse(result.recommendation.fallbackUsed)
        XCTAssertEqual(result.recommendation.recommended, "codex")
        XCTAssertEqual(result.warnings.count, 1, "\(result.warnings)")
    }

    /// A half-life below 1 day is rejected with a clear message instead of
    /// producing NaN weights.
    func testHalfLifeBelowOneIsRejected() {
        for value in ["0", "-3"] {
            XCTAssertThrowsError(try IDDRoute.Recommend.parse([
                "--stats-file", "unused.jsonl",
                "--complexity", "Simple",
                "--scope-loc-estimate", "120",
                "--candidates", "codex",
                "--decay-half-life-days", value,
            ])) { error in
                let message = IDDRoute.Recommend.message(for: error)
                XCTAssertTrue(message.contains("--decay-half-life-days"), message)
            }
        }
    }

    private func makeDecision(issueNumber: Int, agent: String, outcome: Outcome) -> RoutingDecision {
        RoutingDecision(
            ts: Date(),
            issueNumber: issueNumber,
            issueRepo: "test/repo",
            agent: agent,
            agentVersionResolved: nil,
            complexity: .simple,
            scopeFiles: 1,
            scopeLOC: 120,
            scopeSignals: [],
            roundTrips: 1,
            verifyBlocking: 0,
            verifyMedium: 0,
            verifyLow: 0,
            followupsSpawned: 0,
            outcome: outcome,
            outcomeTs: outcome == .inReview ? nil : Date(),
            recordedBy: "test"
        )
    }
}
