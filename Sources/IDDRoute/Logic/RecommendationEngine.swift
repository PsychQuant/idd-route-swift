import Foundation

/// Core recommendation logic. Consumes past `RoutingDecision`s + new issue
/// features, returns a `Recommendation`.
///
/// Algorithm:
///   1. Filter past decisions matching (complexity, scope_class)
///   2. Apply exponential decay: weight = 0.5 ^ (age_days / half_life)
///   3. Group by agent (or family if !strict_version)
///   4. For each candidate with >= min_data_points: score = merge_rate / (avg_rt × (1 + avg_blocking))
///   5. Pick best, compute confidence = best_score / sum_scores
///   6. If no candidate has enough data → fall back to static heuristic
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

            let totalWeight = history.map(\.weight).reduce(0, +)
            let avgRT = history.map { $0.weight * Double($0.decision.roundTrips) }.reduce(0, +) / totalWeight
            let avgBlocking = history.map { $0.weight * Double($0.decision.verifyBlocking) }.reduce(0, +) / totalWeight
            let mergeRate = history
                .filter { $0.decision.outcome == .merged }
                .map(\.weight)
                .reduce(0, +) / totalWeight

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

        // 5. Cold start → static heuristic
        if scores.isEmpty {
            let pick = StaticHeuristic.pick(
                from: candidates,
                complexity: complexity,
                signals: signals
            )
            return Recommendation(
                recommended: pick.recommended,
                confidence: 0.5,  // not data-derived; mark as low-confidence
                dataSource: .staticHeuristic,
                nDataPoints: bucketed.count,
                expected: nil,
                candidates: perAgent,
                fallbackUsed: true,
                reasoning: pick.reasoning
            )
        }

        // 6. Pick best
        let best = scores.max(by: { $0.value < $1.value })!
        let totalScore = scores.values.reduce(0, +)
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
