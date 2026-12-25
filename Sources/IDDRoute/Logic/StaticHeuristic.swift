import Foundation

/// Fallback rubric. `RecommendationEngine` uses it when no candidate can be
/// scored, because no candidate has `min_data_points` finalized outcomes in
/// the bucket (no records at all is a cold start; `in_review` records do not
/// count), or when every score is 0 (no merged outcome).
///
/// Score per signal (additive). Tie → first candidate wins (caller orders
/// list with preferred default first; convention: Codex first because
/// cheaper/faster default for routine work).
///
/// Source: condensed from `references/static-heuristic.md` shipped with
/// the `idd-route` plugin.
public enum StaticHeuristic {
    public struct Score: Sendable {
        public let codex: Int
        public let claude: Int
    }

    /// Score the issue features under the static rubric.
    /// Returns +N for codex, +N for claude. Caller decides which agent
    /// wins based on score difference + tie-breaking convention.
    public static func score(complexity: Complexity, signals: [String]) -> Score {
        var codex = 0
        var claude = 0

        // Per-signal scoring
        for signal in signals {
            switch signal {
            case "explicit_acceptance": codex += 2
            case "single_handler":      codex += 1
            case "test_extension":      codex += 1
            case "mechanical_fix":      codex += 1
            case "hot_context":         claude += 1
            case "design_negotiation":  claude += 2
            case "redesign":            claude += 2
            case "sibling_sweep_needed": claude += 1
            case "cross_repo":          claude += 2
            case "requires_changelog":  claude += 1
            case "breaking_change":     claude += 1
            case "public_api":          claude += 1
            default:                    break  // unknown signal: informational only
            }
        }

        // Complexity baseline
        switch complexity {
        case .simple:  codex += 1
        case .plan:    break  // neutral
        case .spectra: claude += 2
        }

        return Score(codex: codex, claude: claude)
    }

    /// Pick a recommendation from a candidate list using the static rubric.
    ///
    /// Strategy:
    /// 1. Score the codex-vs-claude axis using the rubric above
    /// 2. If any candidate matches the winning family, pick the first such
    ///    candidate from the input order
    /// 3. If no candidate from the winning family is available, pick the
    ///    first candidate (caller's preferred default)
    ///
    /// `fallbackReason` names why the rubric is used; it appears in the
    /// reasoning as "Static heuristic (<reason>): …".
    public static func pick(
        from candidates: [String],
        complexity: Complexity,
        signals: [String],
        fallbackReason: String = "cold start"
    ) -> (recommended: String, reasoning: String, score: Score) {
        let s = score(complexity: complexity, signals: signals)
        let wantCodex = s.codex >= s.claude  // tie → codex (cheaper default)

        let preferred: String?
        if wantCodex {
            preferred = candidates.first { $0.contains("codex") || $0.contains("gpt") }
        } else {
            preferred = candidates.first { $0.contains("claude") }
        }

        let pick = preferred ?? candidates.first ?? "unknown"
        let reasoning = "Static heuristic (\(fallbackReason)): codex score \(s.codex) vs claude score \(s.claude) → "
            + (wantCodex ? "Codex family" : "Claude family")
            + " preferred. Picked first matching candidate from input list."
        return (pick, reasoning, s)
    }
}
