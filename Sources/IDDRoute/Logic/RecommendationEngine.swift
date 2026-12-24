import Foundation

/// Core recommendation logic. Consumes past `RoutingDecision`s + new issue
/// features, returns a `Recommendation`.
///
/// Algorithm:
///   1. Filter past decisions matching (complexity, scope_class)
///   2. Apply exponential decay: weight = 0.5 ^ (age_days / half_life)
///   3. Group by agent (or family if !strict_version)
///   4. For each candidate with >= min_data_points and at least one finalized
///      outcome: score = merge_rate / (avg_rt × (1 + avg_blocking)), where
///      merge_rate counts finalized outcomes only (`in_review` has no outcome
///      yet, so it is neither a merge nor a failure)
///   5. Pick best, compute confidence = best_score / sum_scores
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
        // Set when a candidate has enough records but none of them is
        // finalized yet, so the fallback below is not a cold start.
        var hasPendingOnlyCandidate = false

        for candidate in candidates {
            let key = agentKey(candidate)
            let history = byAgent[key] ?? []

            if history.count < minDataPoints {
                perAgent.append(AgentStats(
                    agent: candidate,
                    n: history.count,
                    roundTrips: nil, blocking: nil, mergeRate: nil, score: nil,
                    status: .insufficientData
                ))
                continue
            }

            // Merge rate is measured over finalized outcomes only. A record
            // that is still `in_review` has no outcome yet; counting it as
            // "not merged" would also pull down the rate of merged work, because
            // `update-outcome` appends the finalized copy and keeps the
            // original `in_review` row. A candidate with no finalized outcome
            // has no merge-rate data (#1).
            let finalized = history.filter { $0.decision.outcome != .inReview }
            let finalizedWeight = finalized.map(\.weight).reduce(0, +)
            guard finalizedWeight > 0 else {
                hasPendingOnlyCandidate = true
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
                fallbackReason = "no merged outcome"
                prefix = "No scored candidate has a merged outcome in this bucket, so every score is 0. "
            } else if hasPendingOnlyCandidate {
                fallbackReason = "no finalized outcome"
                prefix = "Every candidate with enough records is still in_review, so none has a merge rate yet. "
            } else {
                fallbackReason = "cold start"
                prefix = ""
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

        // 6. Pick best
        let best = scores.max(by: { $0.value < $1.value })!
        let confidence = best.value / totalScore
        let bestStats = perAgent.first { $0.agent == best.key }!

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
            reasoning: "\(best.key) has \(bestStats.n) prior similar-bucket decisions with \(Int((bestStats.mergeRate ?? 0) * 100))% merge rate and \(String(format: "%.1f", bestStats.roundTrips ?? 0)) avg round trips, dominating score function (score=\(String(format: "%.3f", best.value)))."
        )
    }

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
