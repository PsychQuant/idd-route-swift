import Foundation

/// Core recommendation logic. Consumes past `RoutingDecision`s + new issue
/// features, returns a `Recommendation`.
///
/// Algorithm:
///   1. Filter past decisions matching (complexity, scope_class)
///   2. Apply exponential decay: weight = 0.5 ^ (age_days / half_life)
///   3. Group by agent (or family if !strict_version)
///   4. For each candidate with >= min_data_points finalized outcomes (and
///      at least one): score = merge_rate / (avg_rt × (1 + avg_blocking)),
///      where merge_rate counts finalized outcomes only (`in_review` has no
///      outcome yet, so it is neither a merge nor a failure)
///   5. Pick best (ties, scores within a relative 1e-9: first in candidate
///      order), compute
///      confidence = best_score / sum_scores
///   6. If no candidate has a score, or every score is 0 (sum_scores <= 0, so
///      step 5 would divide by zero), fall back to static heuristic
public struct RecommendationEngine: Sendable {
    public let decayHalfLifeDays: Int
    public let minDataPoints: Int
    public let strictVersion: Bool
    public let now: Date

    public init(
        decayHalfLifeDays: Int = 30,
        minDataPoints: Int = 5,
        strictVersion: Bool = false,
        now: Date = Date()
    ) {
        self.decayHalfLifeDays = decayHalfLifeDays
        self.minDataPoints = minDataPoints
        self.strictVersion = strictVersion
        self.now = now
    }

    public func recommend(
        candidates: [String],
        complexity: Complexity,
        scopeLOCEstimate: Int,
        signals: [String],
        decisions: [RoutingDecision]
    ) -> Recommendation {
        let scopeClass = ScopeClassifier.classify(loc: scopeLOCEstimate)

        // 1. Filter to similar bucket
        let bucketed = decisions.filter { d in
            d.complexity == complexity
                && ScopeClassifier.classify(loc: d.scopeLOC) == scopeClass
        }

        // 2 + 3. Decay-weight + group by candidate (or family)
        let agentKey: (String) -> String = strictVersion
            ? { $0 }
            : { Self.familyOf($0) }

        var byAgent: [String: [(decision: RoutingDecision, weight: Double)]] = [:]
        for d in bucketed {
            let weight = ExponentialDecay.weight(
                for: d.ts,
                now: now,
                halfLifeDays: decayHalfLifeDays
            )
            let key = agentKey(d.agent)
            byAgent[key, default: []].append((d, weight))
        }

        // 4. Score each candidate
        var perAgent: [AgentStats] = []
        var scores: [String: Double] = [:]
        var finalizedCounts: [String: Int] = [:]
        // What the candidates' records hold, for the fallback reasoning
        // below. Counted once per agent key: two candidates of one family
        // share the same records.
        var countedKeys: Set<String> = []
        var seenCount = 0
        var finalizedCount = 0
        var inReviewCount = 0
        // Candidates whose finalized records all decayed to weight 0.
        var decayedCandidates: [String] = []
        // At least one finalized record is needed whatever min_data_points
        // says: the merge rate divides by the finalized records.
        let minFinalized = max(minDataPoints, 1)

        for candidate in candidates {
            let key = agentKey(candidate)
            let history = byAgent[key] ?? []

            // Merge rate is measured over finalized outcomes only. A record
            // that is still `in_review` has no outcome yet; counting it as
            // "not merged" would also pull down the rate of merged work, because
            // `update-outcome` appends the finalized copy and keeps the
            // original `in_review` row. A candidate with no finalized outcome
            // has no merge-rate data (#1).
            let finalized = history.filter { $0.decision.outcome != .inReview }
            if countedKeys.insert(key).inserted {
                seenCount += history.count
                finalizedCount += finalized.count
                inReviewCount += history.count - finalized.count
            }

            // min_data_points counts finalized records only, the sample the
            // merge rate is computed from. Counted toward the threshold,
            // `in_review` records would let 1 merged + 10 in_review pass as
            // 11 data points with a 100% merge rate over the finalized one (#1).
            if finalized.count < minFinalized {
                perAgent.append(AgentStats(
                    agent: candidate,
                    n: history.count,
                    roundTrips: nil, blocking: nil, mergeRate: nil, score: nil,
                    status: .insufficientData
                ))
                continue
            }

            let finalizedWeight = finalized.map(\.weight).reduce(0, +)
            guard finalizedWeight > 0 else {
                // Enough finalized records, but so old that every weight
                // underflowed to 0: there is no merge rate to compute.
                decayedCandidates.append(candidate)
                perAgent.append(AgentStats(
                    agent: candidate,
                    n: history.count,
                    roundTrips: nil, blocking: nil, mergeRate: nil, score: nil,
                    status: .insufficientData
                ))
                continue
            }

            let totalWeight = history.map(\.weight).reduce(0, +)
            let avgRT = history.map { $0.weight * Double($0.decision.roundTrips) }.reduce(0, +) / totalWeight
            let avgBlocking = history.map { $0.weight * Double($0.decision.verifyBlocking) }.reduce(0, +) / totalWeight
            let mergeRate = finalized
                .filter { $0.decision.outcome == .merged }
                .map(\.weight)
                .reduce(0, +) / finalizedWeight

            // Lower round trips × lower blocking × higher merge rate = better.
            // Tiny epsilon prevents div-by-zero when avgRT == 0 (impossible
            // in practice — round_trips >= 1 by definition, but guards future
            // schema changes that allow 0).
            let denom = max(avgRT * (1 + avgBlocking), 0.0001)
            let score = mergeRate / denom
            scores[candidate] = score
            finalizedCounts[candidate] = finalized.count

            perAgent.append(AgentStats(
                agent: candidate,
                n: history.count,
                roundTrips: avgRT,
                blocking: avgBlocking,
                mergeRate: mergeRate,
                score: score,
                status: nil
            ))
        }

        // 5. Cold start, or no score above 0 → static heuristic.
        // With every score at 0 the ranking has nothing to go on and
        // `best / totalScore` would be 0 / 0 = NaN, which JSONEncoder refuses
        // to encode (#1).
        let totalScore = scores.values.reduce(0, +)
        if scores.isEmpty || !(totalScore > 0) {
            let fallbackReason: String
            let prefix: String
            if !scores.isEmpty {
                // A merged record can be present and still count for nothing
                // once its weight has decayed to 0 (#1).
                fallbackReason = "merge rate 0"
                prefix = "Every scored candidate has a weighted merge rate of 0 in this bucket "
                    + "(no merged outcome, or only merged outcomes whose weight has decayed to 0), "
                    + "so every score is 0. "
            } else if bucketed.isEmpty {
                fallbackReason = "cold start"
                prefix = ""
            } else if seenCount == 0 {
                // The bucket has records, only none of a candidate.
                fallbackReason = "no records for these candidates"
                prefix = "This bucket has \(bucketed.count) record\(bucketed.count == 1 ? "" : "s"), "
                    + "none of them for a candidate. "
            } else {
                // There are records, so this is not a cold start: say what
                // they hold.
                if finalizedCount == 0 {
                    fallbackReason = "no finalized outcome"
                } else if !decayedCandidates.isEmpty {
                    fallbackReason = "finalized outcomes decayed"
                } else {
                    fallbackReason = "too few finalized outcomes"
                }
                var text = "No candidate could be scored in this bucket: "
                    + "\(seenCount) record\(seenCount == 1 ? "" : "s") seen, \(finalizedCount) finalized"
                if inReviewCount > 0 {
                    text += ", \(inReviewCount) still in_review"
                }
                text += "; scoring needs at least \(minFinalized) finalized record\(minFinalized == 1 ? "" : "s") per candidate"
                if !decayedCandidates.isEmpty {
                    text += ", and the finalized records of \(decayedCandidates.joined(separator: ", ")) have decayed to weight 0"
                }
                prefix = text + ". "
            }
            let pick = StaticHeuristic.pick(
                from: candidates,
                complexity: complexity,
                signals: signals,
                fallbackReason: fallbackReason
            )
            let reasoning = prefix + pick.reasoning
            return Recommendation(
                recommended: pick.recommended,
                confidence: 0.5,  // not data-derived; mark as low-confidence
                dataSource: .staticHeuristic,
                nDataPoints: bucketed.count,
                expected: nil,
                candidates: perAgent,
                fallbackUsed: true,
                reasoning: reasoning
            )
        }

        // 6. Pick best. Ties go to the first candidate in input order
        // (`--candidates` says order matters for ties); `Dictionary` order
        // changes from run to run (#1). Scores within a relative 1e-9 of each
        // other are ties: weighted averages of equal values can differ in
        // the last bit (round trips of 3 gave 3 or 1 ulp below 3 depending on
        // the record ages), and a strict `>` let that bit decide.
        var top: (key: String, value: Double)?
        for candidate in candidates {
            guard let score = scores[candidate] else { continue }
            if let current = top {
                if score > current.value + Self.tieTolerance * max(score, current.value) {
                    top = (candidate, score)
                }
            } else {
                top = (candidate, score)
            }
        }
        let best = top!  // scores is not empty here
        let confidence = best.value / totalScore
        let bestStats = perAgent.first { $0.agent == best.key }!
        let bestFinalized = finalizedCounts[best.key] ?? 0

        return Recommendation(
            recommended: best.key,
            confidence: confidence,
            dataSource: .perRepo,  // caller will overwrite to .global if loaded from global jsonl
            nDataPoints: bucketed.count,
            expected: Recommendation.Expected(
                roundTrips: bestStats.roundTrips ?? 0,
                blocking: bestStats.blocking ?? 0,
                mergeRate: bestStats.mergeRate ?? 0
            ),
            candidates: perAgent,
            fallbackUsed: false,
            reasoning: "\(best.key) has \(bestStats.n) prior similar-bucket decisions (\(bestFinalized) finalized) with \(Int((bestStats.mergeRate ?? 0) * 100))% merge rate over the finalized ones and \(String(format: "%.1f", bestStats.roundTrips ?? 0)) avg round trips, dominating score function (score=\(String(format: "%.3f", best.value)))."
        )
    }

    /// Relative difference below which two scores count as a tie.
    static let tieTolerance = 1e-9

    /// Strip patch-level version from agent ID for family rollup.
    /// E.g., `codex-gpt-5.5-xhigh` → `codex-gpt-5.x-xhigh`.
    /// `claude-opus-4.7` → `claude-opus-4.x`.
    /// Conservative — only rolls minor version, not major.
    static func familyOf(_ agent: String) -> String {
        // Match patterns like "5.5", "4.7" and replace second number with "x"
        var result = agent
        let regex = try? NSRegularExpression(pattern: #"(\d+)\.\d+"#)
        if let regex {
            let nsRange = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                range: nsRange,
                withTemplate: "$1.x"
            )
        }
        return result
    }
}
