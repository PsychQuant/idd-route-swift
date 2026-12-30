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
        XCTAssertTrue(rec.reasoning.hasPrefix("Every scored candidate has a weighted merge rate of 0"), rec.reasoning)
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

    // MARK: - Verify report on PR #2 (issue #1)

    /// `min_data_points` counted `in_review` records, while the merge rate
    /// is computed from finalized records only, so one `merged` record next
    /// to ten `in_review` ones was scored as a 100% merge rate and beat a
    /// candidate with 20 finalized outcomes.
    func testMinDataPointsCountsFinalizedRecordsOnly() throws {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)

        let decisions = [makeDecision(
            ts: now, agent: "codex",
            complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
            outcome: .merged
        )] + (0..<10).map { _ in
            makeDecision(
                ts: now, agent: "codex",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .inReview
            )
        } + (0..<19).map { _ in
            makeDecision(
                ts: now, agent: "claude-opus-5-5",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .merged
            )
        } + [makeDecision(
            ts: now, agent: "claude-opus-5-5",
            complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
            outcome: .abandoned
        )]

        let rec = engine.recommend(
            candidates: ["codex", "claude-opus-5-5"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertFalse(rec.fallbackUsed)
        XCTAssertEqual(rec.recommended, "claude-opus-5-5")
        let codexStat = try XCTUnwrap(rec.candidates.first { $0.agent == "codex" })
        XCTAssertEqual(codexStat.status, .insufficientData)
        XCTAssertEqual(codexStat.n, 11)
        XCTAssertNil(codexStat.mergeRate)
        XCTAssertTrue(rec.reasoning.contains("(20 finalized)"), rec.reasoning)
    }

    /// The reasoning must say how many of the records behind the merge rate
    /// are finalized; "10 prior decisions with 100% merge rate" hid that
    /// only 6 of them had an outcome.
    func testReasoningStatesFinalizedCount() {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)

        let decisions = (0..<6).map { _ in
            makeDecision(
                ts: now, agent: "codex",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .merged
            )
        } + (0..<4).map { _ in
            makeDecision(
                ts: now, agent: "codex",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .inReview
            )
        }

        let rec = engine.recommend(
            candidates: ["codex"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertFalse(rec.fallbackUsed)
        XCTAssertTrue(
            rec.reasoning.hasPrefix("codex has 10 prior similar-bucket decisions (6 finalized)"),
            rec.reasoning
        )
    }

    /// Tied scores went to whichever candidate `Dictionary` iterated first,
    /// which changes from run to run. `--candidates` says order matters for
    /// ties: the first top score in input order wins.
    func testTiesPickFirstCandidateInInputOrder() {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)
        let agents = ["codex", "claude-opus-5-5", "gemini-pro"]

        var decisions: [RoutingDecision] = []
        for agent in agents {
            decisions += (0..<5).map { _ in
                makeDecision(
                    ts: now, agent: agent,
                    complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                    outcome: .merged
                )
            }
            decisions += (0..<5).map { _ in
                makeDecision(
                    ts: now, agent: agent,
                    complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                    outcome: .inReview
                )
            }
        }

        let orders = [
            [0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0],
        ].map { $0.map { agents[$0] } }
        for candidates in orders {
            let rec = engine.recommend(
                candidates: candidates,
                complexity: .simple,
                scopeLOCEstimate: 50,
                signals: [],
                decisions: decisions
            )
            XCTAssertFalse(rec.fallbackUsed)
            XCTAssertEqual(rec.recommended, candidates[0], "candidates \(candidates)")
        }
    }

    /// A record far in the future made its decay weight infinite, and
    /// `inf / inf` turned the confidence into NaN, which `JSONEncoder`
    /// refuses, so `recommend` failed for every candidate.
    func testFutureTimestampDoesNotMakeConfidenceNaN() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)  // 2026
        let engine = RecommendationEngine(minDataPoints: 5, now: now)

        let future = try XCTUnwrap(ISO8601DateFormatter().date(from: "2150-01-01T00:00:00Z"))
        let decisions = (0..<5).map { _ in
            makeDecision(
                ts: now, agent: "codex",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .merged
            )
        } + [makeDecision(
            ts: future, agent: "codex",
            complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
            outcome: .merged
        )]

        let rec = engine.recommend(
            candidates: ["codex"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertTrue(rec.confidence.isFinite, "confidence must never be NaN")
        XCTAssertFalse(rec.fallbackUsed)
        XCTAssertEqual(rec.confidence, 1.0, accuracy: 1e-9)
        XCTAssertNoThrow(try RoutingDecision.jsonEncoder.encode(rec))
    }

    /// A half-life of 0 made every weight `pow(0.5, 0 / 0)` = NaN. The CLI
    /// rejects it; the engine must not produce NaN either.
    func testZeroHalfLifeDoesNotMakeWeightsNaN() throws {
        let now = Date()
        let engine = RecommendationEngine(decayHalfLifeDays: 0, minDataPoints: 5, now: now)

        let decisions = (0..<5).map { _ in
            makeDecision(
                ts: now, agent: "codex",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .merged
            )
        }

        let rec = engine.recommend(
            candidates: ["codex"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertFalse(rec.fallbackUsed, rec.reasoning)
        XCTAssertFalse(rec.reasoning.contains("in_review"), rec.reasoning)
        XCTAssertTrue(rec.confidence.isFinite)
        XCTAssertNoThrow(try RoutingDecision.jsonEncoder.encode(rec))
    }

    /// Finalized records so old that their weight underflows to 0 are not
    /// `in_review`; the reasoning said they were.
    func testDecayedFinalizedRecordsAreNotCalledInReview() throws {
        let now = Date()
        let engine = RecommendationEngine(decayHalfLifeDays: 30, minDataPoints: 5, now: now)

        let decisions = (0..<6).map { _ in
            makeDecision(
                ts: now.addingTimeInterval(-200 * 365 * 86_400),  // 200 years old
                agent: "codex",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .merged
            )
        }

        let rec = engine.recommend(
            candidates: ["codex"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertTrue(rec.confidence.isFinite)
        XCTAssertFalse(rec.reasoning.contains("in_review"), rec.reasoning)
        XCTAssertFalse(rec.reasoning.contains("cold start"), rec.reasoning)
        XCTAssertTrue(rec.reasoning.contains("decayed to weight 0"), rec.reasoning)
        XCTAssertNoThrow(try RoutingDecision.jsonEncoder.encode(rec))
    }

    /// No records and `--min-data-points 0` is a cold start, not
    /// "still in_review".
    func testNoRecordsWithMinDataPointsZeroIsColdStart() {
        let engine = RecommendationEngine(minDataPoints: 0)
        let rec = engine.recommend(
            candidates: ["codex", "claude-opus-5-5"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: []
        )

        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertTrue(rec.reasoning.hasPrefix("Static heuristic (cold start):"), rec.reasoning)
    }

    func testFutureTimestampWeighsAsNew() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let w = ExponentialDecay.weight(
            for: now.addingTimeInterval(120 * 365 * 86_400),
            now: now,
            halfLifeDays: 30
        )
        XCTAssertEqual(w, 1.0)
    }

    // MARK: - Verify report on PR #2, round 2 (issue #1)

    /// Two candidates with the same record values score the same, but the
    /// weighted average of round trips of 3 came out as 3 for one set of
    /// record ages and 3 - 1 ulp for another, and the strict `>` gave the
    /// pick to the second candidate. Scores within a relative 1e-9 are ties.
    func testNearEqualScoresAreTiesResolvedByCandidateOrder() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let engine = RecommendationEngine(decayHalfLifeDays: 30, minDataPoints: 5, now: now)
        let day = 86_400.0

        let decisions = [0.0, 1, 2, 3, 4].map { age in
            makeDecision(
                ts: now.addingTimeInterval(-age * day), agent: "codex",
                complexity: .simple, scopeLOC: 50, roundTrips: 3, blocking: 0,
                outcome: .merged
            )
        } + [0.5, 2.5, 4.5, 6.5, 8.5].map { age in
            makeDecision(
                ts: now.addingTimeInterval(-age * day), agent: "claude-opus-5-5",
                complexity: .simple, scopeLOC: 50, roundTrips: 3, blocking: 0,
                outcome: .merged
            )
        }

        for candidates in [["codex", "claude-opus-5-5"], ["claude-opus-5-5", "codex"]] {
            let rec = engine.recommend(
                candidates: candidates,
                complexity: .simple,
                scopeLOCEstimate: 50,
                signals: [],
                decisions: decisions
            )
            XCTAssertFalse(rec.fallbackUsed, rec.reasoning)
            XCTAssertEqual(rec.recommended, candidates[0], "candidates \(candidates)")
            let scores = rec.candidates.compactMap(\.score)
            XCTAssertEqual(scores.count, 2)
            XCTAssertEqual(scores[0], scores[1], accuracy: 1e-12)
        }
    }

    /// A bucket with records, none of them for a candidate, is not a cold
    /// start.
    func testBucketWithOnlyOtherAgentsIsNotColdStart() {
        let now = Date()
        let engine = RecommendationEngine(minDataPoints: 5, now: now)
        let decisions = (0..<10).map { _ in
            makeDecision(
                ts: now, agent: "gemini-pro",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .merged
            )
        }

        let rec = engine.recommend(
            candidates: ["codex", "claude-opus-5-5"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertEqual(rec.nDataPoints, 10)
        XCTAssertFalse(rec.reasoning.contains("cold start"), rec.reasoning)
        XCTAssertTrue(rec.reasoning.contains("none of them for a candidate"), rec.reasoning)
    }

    /// Merged records whose weight decayed to 0 next to a newer `abandoned`
    /// one give a merge rate of 0. The reasoning said there was no merged
    /// outcome in the bucket, which the records contradict.
    func testDecayedMergedRecordsAreNotCalledMissing() {
        let now = Date()
        let engine = RecommendationEngine(decayHalfLifeDays: 30, minDataPoints: 5, now: now)
        let decisions = (0..<5).map { _ in
            makeDecision(
                ts: now.addingTimeInterval(-200 * 365 * 86_400),  // 200 years old
                agent: "codex",
                complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
                outcome: .merged
            )
        } + [makeDecision(
            ts: now, agent: "codex",
            complexity: .simple, scopeLOC: 50, roundTrips: 1, blocking: 0,
            outcome: .abandoned
        )]

        let rec = engine.recommend(
            candidates: ["codex"],
            complexity: .simple,
            scopeLOCEstimate: 50,
            signals: [],
            decisions: decisions
        )

        XCTAssertTrue(rec.fallbackUsed)
        XCTAssertFalse(rec.reasoning.contains("has a merged outcome"), rec.reasoning)
        XCTAssertTrue(rec.reasoning.contains("decayed to 0"), rec.reasoning)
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
