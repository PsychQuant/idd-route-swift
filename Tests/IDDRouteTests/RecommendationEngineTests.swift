import XCTest
@testable import IDDRoute

final class RecommendationEngineTests: XCTestCase {

    // MARK: - Cold start (insufficient data → static heuristic fallback)

    func testColdStartWithNoDecisionsFallsBackToHeuristic() {
        let engine = RecommendationEngine(decayHalfLifeDays: 30, minDataPoints: 5)
        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh", "claude-opus-4.7"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: ["explicit_acceptance", "single_handler"],
            decisions: []
        )
        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertEqual(rec.dataSource, .staticHeuristic)
        XCTAssertEqual(rec.recommended, "codex-gpt-5.5-xhigh")  // signals favor codex
        XCTAssertTrue(rec.reasoning.hasPrefix("Static heuristic (cold start):"), rec.reasoning)
    }

    func testColdStartWithSpectraComplexityFallsBackToClaude() {
        let engine = RecommendationEngine(minDataPoints: 5)
        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh", "claude-opus-4.7"],
            complexity: .spectra,
            scopeLOCEstimate: 1000,
            signals: ["redesign", "cross_repo"],
            decisions: []
        )
        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertEqual(rec.recommended, "claude-opus-4.7")
    }

    // MARK: - Single-agent dominance (warm cache)

    func testWarmDataPicksDominantAgent() {
        let now = Date()
        let engine = RecommendationEngine(
            decayHalfLifeDays: 30,
            minDataPoints: 5,
            now: now
        )

        // 8 codex records on Simple+small all merged with 1 round trip
        var decisions = (0..<8).map { i in
            makeDecision(
                ts: now.addingTimeInterval(-Double(i) * 86_400),  // i days old
                agent: "codex-gpt-5.5-xhigh",
                complexity: .simple,
                scopeLOC: 50,
                roundTrips: 1,
                blocking: 0,
                outcome: .merged
            )
        }
        // 5 claude records on same bucket but with 3 round trips and 1 blocking
        decisions += (0..<5).map { i in
            makeDecision(
                ts: now.addingTimeInterval(-Double(i) * 86_400),
                agent: "claude-opus-4.7",
                complexity: .simple,
                scopeLOC: 50,
                roundTrips: 3,
                blocking: 1,
                outcome: .merged
            )
        }

        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh", "claude-opus-4.7"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertFalse(rec.fallbackUsed)
        XCTAssertEqual(rec.dataSource, .perRepo)
        XCTAssertEqual(rec.recommended, "codex-gpt-5.5-xhigh")
        XCTAssertGreaterThan(rec.confidence, 0.7)  // dominant
        XCTAssertEqual(rec.candidates.count, 2)
    }

    // MARK: - Insufficient data for some candidates

    func testInsufficientDataAgentReportsStatusInsufficient() {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)

        // 6 codex records, only 2 claude records
        var decisions = (0..<6).map { i in
            makeDecision(
                ts: now.addingTimeInterval(-Double(i) * 86_400),
                agent: "codex-gpt-5.5-xhigh",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0, outcome: .merged
            )
        }
        decisions += (0..<2).map { _ in
            makeDecision(
                ts: now, agent: "claude-opus-4.7",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0, outcome: .merged
            )
        }

        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh", "claude-opus-4.7"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertEqual(rec.recommended, "codex-gpt-5.5-xhigh")
        let claudeStat = rec.candidates.first { $0.agent == "claude-opus-4.7" }!
        XCTAssertEqual(claudeStat.status, .insufficientData)
        XCTAssertEqual(claudeStat.n, 2)
    }

    // MARK: - Bucket isolation (different complexity → not counted)

    func testDifferentComplexityNotCountedInBucket() {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)

        // 8 codex records but on Spectra (different bucket from query)
        let decisions = (0..<8).map { _ in
            makeDecision(
                ts: now, agent: "codex-gpt-5.5-xhigh",
                complexity: .spectra,  // different from query
                scopeLOC: 50, roundTrips: 1, blocking: 0, outcome: .merged
            )
        }

        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh", "claude-opus-4.7"],
            complexity: .simple,  // query for Simple, no records match
            scopeLOCEstimate: 50,
            signals: ["mechanical_fix"],
            decisions: decisions
        )

        XCTAssertTrue(rec.fallbackUsed, "no matching bucket → fallback")
    }

    // MARK: - Decay weighting

    func testRecentDecisionsWeightMoreThanOld() {
        let now = Date()
        let engine = RecommendationEngine(
            decayHalfLifeDays: 30,
            minDataPoints: 3,
            now: now
        )

        // 5 codex records: 4 old (180 days) all FAILED + 1 recent SUCCESS
        var decisions = (0..<4).map { _ in
            makeDecision(
                ts: now.addingTimeInterval(-180 * 86_400),
                agent: "codex-gpt-5.5-xhigh",
                complexity: .simple, scopeLOC: 50, roundTrips: 5, blocking: 3,
                outcome: .abandoned
            )
        }
        decisions.append(makeDecision(
            ts: now,
            agent: "codex-gpt-5.5-xhigh",
            complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
            outcome: .merged
        ))

        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        // The 1 recent merged record at weight=1 vs 4 old abandoned at weight≈0.015 each
        // → effective merge rate weighted = 1 / (1 + 0.06) ≈ 0.94
        XCTAssertNotNil(rec.candidates.first?.mergeRate)
        XCTAssertGreaterThan(rec.candidates[0].mergeRate ?? 0, 0.8)
    }

    // MARK: - Family rollup (strict_version=false)

    func testFamilyRollupAggregatesAcrossPatchVersions() {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, strictVersion: false, now: now)

        // Mix of codex 5.5 and codex 5.4 — should roll up to codex-gpt-5.x-xhigh
        let decisions = (0..<3).map { _ in
            makeDecision(ts: now, agent: "codex-gpt-5.5-xhigh",
                         complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0, outcome: .merged)
        } + (0..<3).map { _ in
            makeDecision(ts: now, agent: "codex-gpt-5.4-xhigh",
                         complexity: .simple, scopeLOC: 50, roundTrips: 2, blocking: 0, outcome: .merged)
        }

        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        // With family rollup: 6 records aggregate (3 + 3) → meets min_data_points=5
        XCTAssertFalse(rec.fallbackUsed)
        XCTAssertEqual(rec.candidates.first?.n, 6)
    }

    func testFamilyRollupHelper() {
        XCTAssertEqual(RecommendationEngine.familyOf("codex-gpt-5.5-xhigh"), "codex-gpt-5.x-xhigh")
        XCTAssertEqual(RecommendationEngine.familyOf("claude-opus-4.7"), "claude-opus-4.x")
        XCTAssertEqual(RecommendationEngine.familyOf("claude-sonnet-4.6"), "claude-sonnet-4.x")
    }

    // MARK: - Outcomes that are not finalized (issue #1)

    /// Mirrors the report in issue #1: every record of the only candidate
    /// with data is `in_review`. The merge rate had no finalized outcome to
    /// work from, every score was 0, and `best / total` was NaN, which
    /// `JSONEncoder` refuses to encode.
    func testAllInReviewBucketFallsBackInsteadOfNaN() throws {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)

        let decisions = (0..<11).map { i in
            makeDecision(
                ts: now.addingTimeInterval(-Double(i) * 86_400),
                agent: "codex",
                complexity: .simple, scopeLOC: 120, roundTrips: 1, blocking: 0,
                outcome: .inReview
            )
        }

        let rec = engine.recommend(
            candidates: ["claude-opus-5-5", "codex"],
            complexity: .simple,
            scopeLOCEstimate: 120,
            signals: [],
            decisions: decisions
        )

        XCTAssertTrue(rec.confidence.isFinite, "confidence must never be NaN")
        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertEqual(rec.dataSource, .staticHeuristic)
        XCTAssertEqual(rec.confidence, 0.5)
        XCTAssertEqual(rec.nDataPoints, 11)

        let codexStat = try XCTUnwrap(rec.candidates.first { $0.agent == "codex" })
        XCTAssertEqual(codexStat.status, .insufficientData)
        XCTAssertEqual(codexStat.n, 11)
        XCTAssertNil(codexStat.mergeRate)
        XCTAssertNil(codexStat.score)

        // Not a cold start: there is data, it just has no outcome yet.
        XCTAssertFalse(rec.reasoning.contains("cold start"), rec.reasoning)
        XCTAssertTrue(rec.reasoning.contains("in_review"), rec.reasoning)

        XCTAssertNoThrow(try RoutingDecision.jsonEncoder.encode(rec))
    }

    /// Every finalized outcome is `abandoned`: the merge rates are real, but
    /// all scores are 0, so the ranking has nothing to go on and the
    /// division by the score total was NaN as well.
    func testAllScoresZeroFallsBackInsteadOfNaN() throws {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)

        let decisions = (0..<6).map { _ in
            makeDecision(
                ts: now, agent: "codex-gpt-5.5-xhigh",
                complexity: .plan, scopeLOC: 600, roundTrips: 2, blocking: 1,
                outcome: .abandoned
            )
        } + (0..<6).map { _ in
            makeDecision(
                ts: now, agent: "claude-opus-4.7",
                complexity: .plan, scopeLOC: 600, roundTrips: 1, blocking: 0,
                outcome: .abandoned
            )
        }

        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh", "claude-opus-4.7"],
            complexity: .plan,
            scopeLOCEstimate: 600,
            signals: ["design_negotiation"],
            decisions: decisions
        )

        XCTAssertTrue(rec.confidence.isFinite, "confidence must never be NaN")
        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertEqual(rec.dataSource, .staticHeuristic)
        XCTAssertEqual(rec.confidence, 0.5)
        XCTAssertNil(rec.expected)
        // The measured stats are still reported for each candidate.
        XCTAssertEqual(rec.candidates.compactMap(\.mergeRate), [0, 0])
        XCTAssertTrue(rec.reasoning.hasPrefix("No scored candidate has a merged outcome"), rec.reasoning)
        XCTAssertFalse(rec.reasoning.contains("cold start"), rec.reasoning)

        XCTAssertNoThrow(try RoutingDecision.jsonEncoder.encode(rec))
    }

    /// `in_review` records have no outcome yet. `update-outcome` appends a
    /// finalized copy and keeps the original `in_review` row, so counting
    /// `in_review` as "not merged" pulled the merge rate of merged work down.
    func testInReviewRecordsAreLeftOutOfMergeRate() throws {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)

        let decisions = (0..<5).map { _ in
            makeDecision(
                ts: now, agent: "codex-gpt-5.5-xhigh",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .inReview
            )
        } + (0..<5).map { _ in
            makeDecision(
                ts: now, agent: "codex-gpt-5.5-xhigh",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .merged
            )
        }

        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertFalse(rec.fallbackUsed)
        let stat = try XCTUnwrap(rec.candidates.first)
        XCTAssertEqual(stat.n, 10)
        XCTAssertEqual(try XCTUnwrap(stat.mergeRate), 1.0, accuracy: 1e-9)
        XCTAssertEqual(rec.confidence, 1.0, accuracy: 1e-9)
    }

    /// One candidate has only `in_review` records, another has finalized
    /// data: the data-driven path still runs for the second one, and the
    /// first is reported as having no merge-rate data rather than a 0% rate.
    func testInReviewOnlyCandidateDoesNotBlockOthers() throws {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)

        let decisions = (0..<7).map { _ in
            makeDecision(
                ts: now, agent: "codex-gpt-5.5-xhigh",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .inReview
            )
        } + (0..<6).map { _ in
            makeDecision(
                ts: now, agent: "claude-opus-4.7",
                complexity: .simple, scopeLOC: 50, roundTrips: 2, blocking: 0,
                outcome: .merged
            )
        }

        let rec = engine.recommend(
            candidates: ["codex-gpt-5.5-xhigh", "claude-opus-4.7"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: ["mechanical_fix"],
            decisions: decisions
        )

        XCTAssertFalse(rec.fallbackUsed)
        XCTAssertEqual(rec.dataSource, .perRepo)
        XCTAssertEqual(rec.recommended, "claude-opus-4.7")
        XCTAssertEqual(rec.confidence, 1.0, accuracy: 1e-9)

        let codexStat = try XCTUnwrap(rec.candidates.first { $0.agent == "codex-gpt-5.5-xhigh" })
        XCTAssertEqual(codexStat.status, .insufficientData)
        XCTAssertEqual(codexStat.n, 7)
        XCTAssertNil(codexStat.mergeRate)

        XCTAssertNoThrow(try RoutingDecision.jsonEncoder.encode(rec))
    }

    // MARK: - Helper

    private func makeDecision(
        ts: Date,
        agent: String,
        complexity: Complexity,
        scopeLOC: Int,
        roundTrips: Int,
        blocking: Int,
        outcome: Outcome
    ) -> RoutingDecision {
        RoutingDecision(
            ts: ts,
            issueNumber: Int.random(in: 1...10000),
            issueRepo: "test/repo",
            agent: agent,
            agentVersionResolved: nil,
            complexity: complexity,
            scopeFiles: 1,
            scopeLOC: scopeLOC,
            scopeSignals: [],
            roundTrips: roundTrips,
            verifyBlocking: blocking,
            verifyMedium: 0,
            verifyLow: 0,
            followupsSpawned: 0,
            outcome: outcome,
            outcomeTs: outcome == .inReview ? nil : ts,
            recordedBy: "test"
        )
    }
}
